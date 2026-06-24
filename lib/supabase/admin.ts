import { createClient } from "@supabase/supabase-js"

/**
 * Admin client using the SERVICE ROLE key — bypasses RLS entirely.
 *
 * This must NEVER be imported into any file that ships to the browser, and
 * the service role key must NEVER be prefixed with NEXT_PUBLIC_. Use this
 * only in:
 *   - the Stripe webhook handler (writing orders/entitlements on behalf of
 *     whichever customer the webhook event refers to — there's no logged-in
 *     "current user" in a webhook request)
 *   - the signed-download route, after independently verifying the
 *     requesting user's entitlement with the RLS-respecting client first
 *   - the free-product grant route, for the same reason
 *
 * Calling this lazily (inside a function, not at module load) means a
 * missing env var only breaks the routes that actually need it, rather than
 * crashing the whole app at build/import time.
 */
export function createSupabaseAdminClient() {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL
  const serviceRoleKey = process.env.SUPABASE_SERVICE_ROLE_KEY

  if (!url || !serviceRoleKey) {
    throw new Error(
      "Missing NEXT_PUBLIC_SUPABASE_URL or SUPABASE_SERVICE_ROLE_KEY. " +
        "The admin client must only be used server-side, where these are set."
    )
  }

  return createClient(url, serviceRoleKey, {
    auth: {
      autoRefreshToken: false,
      persistSession: false,
    },
  })
}
