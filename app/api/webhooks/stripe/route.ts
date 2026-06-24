import { NextResponse } from "next/server"
import type Stripe from "stripe"
import { stripe } from "@/lib/stripe/client"
import { createSupabaseAdminClient } from "@/lib/supabase/admin"

// Next.js App Router gives you the raw body by default for route handlers,
// which is exactly what Stripe signature verification needs — no special
// config required here (unlike the old Pages API `bodyParser: false`).

/**
 * POST /api/webhooks/stripe
 *
 * Handles the full lifecycle needed for both one_time and subscription
 * products:
 *
 *   checkout.session.completed        → mark order paid, grant entitlement
 *   invoice.paid                      → subscription renewal succeeded,
 *                                        refresh entitlement expiry
 *   invoice.payment_failed            → subscription renewal failed,
 *                                        flag it (entitlement left alone —
 *                                        Stripe's own Smart Retries get a
 *                                        chance before we revoke anything)
 *   customer.subscription.deleted     → subscription canceled/ended,
 *                                        revoke entitlement
 *   charge.refunded                   → one_time purchase refunded,
 *                                        revoke entitlement
 */
export async function POST(request: Request) {
  const signature = request.headers.get("stripe-signature")
  const body = await request.text()

  if (!signature) {
    return NextResponse.json({ error: "Missing stripe-signature header" }, { status: 400 })
  }

  let event: Stripe.Event
  try {
    event = stripe.webhooks.constructEvent(
      body,
      signature,
      process.env.STRIPE_WEBHOOK_SECRET!
    )
  } catch (err) {
    console.error("Stripe webhook signature verification failed:", err)
    return NextResponse.json({ error: "Invalid signature" }, { status: 400 })
  }

  const admin = createSupabaseAdminClient()

  // --- Idempotency gate -----------------------------------------------------
  // Insert first, before any side effect. If this conflicts, another
  // delivery of the same event already ran (or is running) — return 200
  // immediately so Stripe stops retrying, without redoing any work.
  const { error: dedupeError } = await admin
    .from("stripe_webhook_events")
    .insert({ id: event.id, event_type: event.type })

  if (dedupeError) {
    // Unique violation = duplicate delivery, the expected/common case.
    // Anything else is logged but still acknowledged — Stripe retrying a
    // failed *database write* won't fix a database write, only burns retries.
    if (dedupeError.code === "23505") {
      return NextResponse.json({ received: true, deduped: true })
    }
    console.error("Failed to record webhook event id:", dedupeError)
    return NextResponse.json({ received: true, warning: "dedupe write failed" })
  }

  try {
    switch (event.type) {
      case "checkout.session.completed": {
        await handleCheckoutSessionCompleted(admin, event.data.object as Stripe.Checkout.Session)
        break
      }
      case "invoice.paid": {
        await handleInvoicePaid(admin, event.data.object as Stripe.Invoice)
        break
      }
      case "invoice.payment_failed": {
        await handleInvoicePaymentFailed(admin, event.data.object as Stripe.Invoice)
        break
      }
      case "customer.subscription.deleted": {
        await handleSubscriptionDeleted(admin, event.data.object as Stripe.Subscription)
        break
      }
      case "charge.refunded": {
        await handleChargeRefunded(admin, event.data.object as Stripe.Charge)
        break
      }
      default:
        // Unhandled event types are expected and fine — Stripe sends many
        // event types we don't act on. Acknowledge and move on.
        break
    }
  } catch (err) {
    // A processing failure here means Stripe will retry the same event
    // later, and our dedupe row is already inserted — that's intentional:
    // we'd rather investigate a logged failure than risk double-processing
    // (e.g. double-granting) on automatic retry. See README for the
    // operational note on requeueing if you need to reprocess by hand.
    console.error(`Error processing Stripe event ${event.id} (${event.type}):`, err)
    return NextResponse.json({ error: "Processing failed" }, { status: 500 })
  }

  return NextResponse.json({ received: true })
}

// ----------------------------------------------------------------------------
// checkout.session.completed
// Covers BOTH one_time purchases and the initial cycle of a subscription.
// ----------------------------------------------------------------------------
async function handleCheckoutSessionCompleted(
  admin: ReturnType<typeof createSupabaseAdminClient>,
  session: Stripe.Checkout.Session
) {
  const productId = session.metadata?.product_id
  const clientId = session.metadata?.client_id

  if (!productId || !clientId) {
    console.error("checkout.session.completed missing metadata", session.id)
    return
  }

  const { data: order, error: orderError } = await admin
    .from("orders")
    .update({
      status: "paid",
      stripe_payment_intent_id:
        typeof session.payment_intent === "string" ? session.payment_intent : null,
      stripe_subscription_id:
        typeof session.subscription === "string" ? session.subscription : null,
    })
    .eq("stripe_checkout_session_id", session.id)
    .select("id")
    .single()

  if (orderError || !order) {
    console.error("Could not find/update order for session", session.id, orderError)
    return
  }

  // For subscriptions, expires_at gets set to the first period end by the
  // invoice.paid handler that fires right alongside this event — leaving it
  // null here is fine; invoice.paid will set the real value within moments.
  const { error: entitlementError } = await admin.from("entitlements").upsert(
    { client_id: clientId, product_id: productId, order_id: order.id, revoked_at: null },
    { onConflict: "client_id,product_id" }
  )

  if (entitlementError) {
    console.error("Could not grant entitlement for order", order.id, entitlementError)
  }
}

// ----------------------------------------------------------------------------
// invoice.paid
// Fires for the first subscription invoice AND every renewal. We use it to
// (re)set entitlements.expires_at to the new period end, which is what
// actually keeps a subscriber's access alive cycle over cycle.
// ----------------------------------------------------------------------------
async function handleInvoicePaid(
  admin: ReturnType<typeof createSupabaseAdminClient>,
  invoice: Stripe.Invoice
) {
  // By default (no `expand` requested), Stripe sends this as a plain string
  // ID, not the expanded Subscription object — the type guard below handles
  // both shapes defensively, but the plain-string case is what actually
  // arrives in a webhook payload.
  const subscriptionId =
    typeof invoice.parent?.subscription_details?.subscription === "string"
      ? invoice.parent.subscription_details.subscription
      : invoice.parent?.subscription_details?.subscription?.id

  if (!subscriptionId) return // not a subscription invoice (e.g. one-off invoice) — nothing to do

  const subscription = await stripe.subscriptions.retrieve(subscriptionId)
  const productId = subscription.metadata?.product_id
  const clientId = subscription.metadata?.client_id

  if (!productId || !clientId) {
    console.error("Subscription missing product/client metadata", subscriptionId)
    return
  }

  const currentPeriodEnd = subscription.items.data[0]?.current_period_end
  const expiresAt = currentPeriodEnd
    ? new Date(currentPeriodEnd * 1000).toISOString()
    : null

  const { error } = await admin
    .from("entitlements")
    .update({ expires_at: expiresAt, revoked_at: null })
    .eq("client_id", clientId)
    .eq("product_id", productId)

  if (error) {
    console.error("Could not refresh entitlement expiry for renewal", subscriptionId, error)
  }

  // Keep orders.stripe_subscription_id populated even if this is a renewal
  // invoice rather than the original checkout (defensive — normally already
  // set by handleCheckoutSessionCompleted).
  await admin
    .from("orders")
    .update({ stripe_subscription_id: subscriptionId })
    .eq("client_id", clientId)
    .eq("product_id", productId)
    .is("stripe_subscription_id", null)
}

// ----------------------------------------------------------------------------
// invoice.payment_failed
// A renewal didn't go through. We deliberately do NOT revoke here —
// Stripe's own Smart Retries will attempt the charge again over the
// configured retry window, and yanking access on the first failure is a
// worse experience than a brief grace period. This just logs the failure;
// wire in your own dunning notification (the whole point of this site!)
// at this point if you want a Klaviyo/GHL alert to fire from here too.
// ----------------------------------------------------------------------------
async function handleInvoicePaymentFailed(
  admin: ReturnType<typeof createSupabaseAdminClient>,
  invoice: Stripe.Invoice
) {
  const subscriptionId =
    typeof invoice.parent?.subscription_details?.subscription === "string"
      ? invoice.parent.subscription_details.subscription
      : invoice.parent?.subscription_details?.subscription?.id

  console.warn(
    `Renewal payment failed for subscription ${subscriptionId ?? "unknown"} ` +
      `(invoice ${invoice.id}). Entitlement left active pending Stripe retry/dunning.`
  )

  // Hook point: insert a row into a future `dunning_events` table, or call
  // out to Klaviyo/GHL here, if/when that automation is built.
  void admin // keep the parameter used; remove once a real handler body exists
}

// ----------------------------------------------------------------------------
// customer.subscription.deleted
// Fires when a subscription is fully canceled (immediately, or at period
// end if cancel_at_period_end was used and the period has now ended).
// ----------------------------------------------------------------------------
async function handleSubscriptionDeleted(
  admin: ReturnType<typeof createSupabaseAdminClient>,
  subscription: Stripe.Subscription
) {
  const productId = subscription.metadata?.product_id
  const clientId = subscription.metadata?.client_id

  if (!productId || !clientId) {
    console.error("Deleted subscription missing metadata", subscription.id)
    return
  }

  const { error } = await admin
    .from("entitlements")
    .update({ revoked_at: new Date().toISOString() })
    .eq("client_id", clientId)
    .eq("product_id", productId)
    .is("revoked_at", null)

  if (error) {
    console.error("Could not revoke entitlement on subscription deletion", subscription.id, error)
  }
}

// ----------------------------------------------------------------------------
// charge.refunded
// Covers one_time products. (Subscription refunds are rarer and typically
// paired with a cancellation, which the subscription.deleted handler above
// already covers — this is specifically for "give the Stripe Audit buyer
// their money back," not a renewal refund.)
// ----------------------------------------------------------------------------
async function handleChargeRefunded(
  admin: ReturnType<typeof createSupabaseAdminClient>,
  charge: Stripe.Charge
) {
  const paymentIntentId =
    typeof charge.payment_intent === "string" ? charge.payment_intent : charge.payment_intent?.id

  if (!paymentIntentId) return

  const { data: order, error: findError } = await admin
    .from("orders")
    .update({ status: "refunded" })
    .eq("stripe_payment_intent_id", paymentIntentId)
    .select("id, client_id, product_id")
    .single()

  if (findError || !order) {
    console.error("Could not find order for refunded charge", charge.id, findError)
    return
  }

  const { error: revokeError } = await admin
    .from("entitlements")
    .update({ revoked_at: new Date().toISOString() })
    .eq("client_id", order.client_id)
    .eq("product_id", order.product_id)
    .is("revoked_at", null)

  if (revokeError) {
    console.error("Could not revoke entitlement after refund", order.id, revokeError)
  }
}
