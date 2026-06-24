import { NextResponse } from "next/server"
import { stripe } from "@/lib/stripe/client"
import { createSupabaseServerClient } from "@/lib/supabase/server"
import { createSupabaseAdminClient } from "@/lib/supabase/admin"

/**
 * POST /api/checkout
 * Body: { productSlug: string }
 *
 * Creates a Stripe Checkout Session for a paid product (one_time or
 * subscription) and a matching `orders` row with status 'pending'. The
 * order is linked to the session id so the webhook handler can find it
 * again once Stripe confirms payment.
 *
 * Free products don't come through here — see /api/checkout/free.
 */
export async function POST(request: Request) {
  const { productSlug } = await request.json().catch(() => ({}))

  if (!productSlug || typeof productSlug !== "string") {
    return NextResponse.json({ error: "Missing productSlug" }, { status: 400 })
  }

  const supabase = await createSupabaseServerClient()

  const { data: authData } = await supabase.auth.getUser()
  const user = authData?.user

  if (!user) {
    return NextResponse.json(
      { error: "You must be logged in to start checkout." },
      { status: 401 }
    )
  }

  // Read with the user's own session — RLS allows reading any `active`
  // product, which is exactly what's needed here.
  const { data: product, error: productError } = await supabase
    .from("products")
    .select("id, slug, name, kind, price_cents, currency, billing_period, status, stripe_price_id")
    .eq("slug", productSlug)
    .single()

  if (productError || !product) {
    return NextResponse.json({ error: "Product not found." }, { status: 404 })
  }

  if (product.status !== "active") {
    return NextResponse.json(
      { error: "This product isn't currently available." },
      { status: 400 }
    )
  }

  if (product.kind === "free") {
    return NextResponse.json(
      { error: "Free products don't use this endpoint — use /api/checkout/free." },
      { status: 400 }
    )
  }

  if (!product.stripe_price_id) {
    return NextResponse.json(
      { error: "This product isn't connected to a Stripe Price yet." },
      { status: 500 }
    )
  }

  const siteUrl = process.env.NEXT_PUBLIC_SITE_URL ?? "http://localhost:3000"
  const mode = product.kind === "subscription" ? "subscription" : "payment"

  const session = await stripe.checkout.sessions.create({
    mode,
    line_items: [{ price: product.stripe_price_id, quantity: 1 }],
    customer_email: user.email ?? undefined,
    client_reference_id: user.id,
    success_url: `${siteUrl}/client/orders/success?session_id={CHECKOUT_SESSION_ID}`,
    cancel_url: `${siteUrl}/pricing`,
    metadata: {
      product_id: product.id,
      product_slug: product.slug,
      client_id: user.id,
    },
    // For subscriptions, the subscription itself also needs this metadata —
    // checkout.session.completed gives you the session, but later renewal
    // events (invoice.paid, customer.subscription.updated) only carry the
    // subscription object, which needs its own link back to product_id.
    ...(mode === "subscription"
      ? {
          subscription_data: {
            metadata: {
              product_id: product.id,
              product_slug: product.slug,
              client_id: user.id,
            },
          },
        }
      : {}),
  })

  // Use the admin client for the write: this is the user's own order being
  // created on their behalf via a trusted server route, not a user-initiated
  // direct table write, so going through RLS here would just mean
  // re-deriving the same admin check. The user identity (client.id) was
  // already verified above via their session.
  const admin = createSupabaseAdminClient()

  const { error: orderError } = await admin.from("orders").insert({
    client_id: user.id,
    product_id: product.id,
    status: "pending",
    amount_cents: product.price_cents,
    currency: product.currency,
    stripe_checkout_session_id: session.id,
  })

  if (orderError) {
    // Don't leave an orphaned Checkout Session if we couldn't record the order.
    await stripe.checkout.sessions.expire(session.id).catch(() => {})
    return NextResponse.json(
      { error: "Could not start checkout. Please try again." },
      { status: 500 }
    )
  }

  return NextResponse.json({ url: session.url })
}
