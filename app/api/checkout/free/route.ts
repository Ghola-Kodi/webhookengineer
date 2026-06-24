import { NextResponse } from "next/server"
import { createSupabaseAdminClient } from "@/lib/supabase/admin"

/**
 * POST /api/checkout/free
 * Body: { productSlug: string, email: string, fullName?: string }
 *
 * For `kind = 'free'` products only (e.g. the Revenue Audit Checklist).
 * Skips Stripe entirely per design decision: capture an email, create (or
 * reuse) a client_profiles-linked auth identity, and grant the entitlement
 * directly. No payment, no webhook round-trip.
 *
 * Uses the admin client throughout because the person submitting this form
 * may not have an account yet — there's no user session to read with RLS.
 */
export async function POST(request: Request) {
  const { productSlug, email, fullName } = await request
    .json()
    .catch(() => ({}))

  if (!productSlug || typeof productSlug !== "string") {
    return NextResponse.json({ error: "Missing productSlug" }, { status: 400 })
  }
  if (!email || typeof email !== "string" || !email.includes("@")) {
    return NextResponse.json({ error: "A valid email is required." }, { status: 400 })
  }

  const admin = createSupabaseAdminClient()

  const { data: product, error: productError } = await admin
    .from("products")
    .select("id, slug, kind, status")
    .eq("slug", productSlug)
    .single()

  if (productError || !product) {
    return NextResponse.json({ error: "Product not found." }, { status: 404 })
  }
  if (product.kind !== "free") {
    return NextResponse.json(
      { error: "This product requires checkout — use /api/checkout instead." },
      { status: 400 }
    )
  }
  if (product.status !== "active") {
    return NextResponse.json(
      { error: "This product isn't currently available." },
      { status: 400 }
    )
  }

  // Find or create the auth user for this email. Supabase doesn't have a
  // simple "find user by email" admin call exposed as a single lookup, so we
  // attempt creation first and fall back to lookup on the "already exists"
  // case — this keeps it to one round trip in the common (new lead) case.
  let clientId: string

  const { data: created, error: createError } =
    await admin.auth.admin.createUser({
      email,
      email_confirm: false, // they haven't verified anything yet, just left an email
      user_metadata: fullName ? { full_name: fullName } : undefined,
    })

  if (created?.user) {
    clientId = created.user.id
  } else if (
    createError?.message?.toLowerCase().includes("already") ||
    createError?.status === 422
  ) {
    const { data: listData, error: listError } =
      await admin.auth.admin.listUsers()
    const existing = listData?.users.find(
      (u) => u.email?.toLowerCase() === email.toLowerCase()
    )
    if (listError || !existing) {
      return NextResponse.json(
        { error: "Could not look up your account. Please try again." },
        { status: 500 }
      )
    }
    clientId = existing.id
  } else {
    return NextResponse.json(
      { error: "Could not create your account. Please try again." },
      { status: 500 }
    )
  }

  // A free "order" still gets a record for consistency with the rest of the
  // funnel (so reporting can answer "how many people got the checklist"
  // alongside paid products in one query) — created already 'paid' since no
  // payment confirmation step exists for $0.
  const { data: order, error: orderError } = await admin
    .from("orders")
    .insert({
      client_id: clientId,
      product_id: product.id,
      status: "paid",
      amount_cents: 0,
    })
    .select("id")
    .single()

  if (orderError || !order) {
    return NextResponse.json(
      { error: "Could not record your request. Please try again." },
      { status: 500 }
    )
  }

  // Grant the entitlement. on_conflict matches the partial unique index from
  // 0002 (one active entitlement per client+product) — if they already
  // grabbed this free resource before, this is a harmless no-op rather than
  // a duplicate row or an error.
  const { error: entitlementError } = await admin
    .from("entitlements")
    .upsert(
      { client_id: clientId, product_id: product.id, order_id: order.id },
      { onConflict: "client_id,product_id", ignoreDuplicates: true }
    )

  if (entitlementError) {
    return NextResponse.json(
      { error: "Could not grant access. Please try again." },
      { status: 500 }
    )
  }

  // Send them a magic link so they can immediately log into the client space
  // and download — no separate password-creation step for a free download.
  await admin.auth.admin.generateLink({
    type: "magiclink",
    email,
  })

  return NextResponse.json({
    ok: true,
    message: "Check your email for a link to access your download.",
  })
}
