import Stripe from "stripe"

if (!process.env.STRIPE_SECRET_KEY) {
  throw new Error("Missing STRIPE_SECRET_KEY environment variable.")
}

/**
 * Single shared Stripe client. Pin the apiVersion explicitly rather than
 * leaving it on "whatever the installed SDK defaults to" — Stripe ties API
 * version to response shape, and an unpinned version will silently change
 * behavior on a dependency bump.
 */
export const stripe = new Stripe(process.env.STRIPE_SECRET_KEY, {
  apiVersion: "2026-05-27.dahlia",
  typescript: true,
})
