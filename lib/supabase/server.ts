import { createServerClient } from "@supabase/ssr"
import { cookies } from "next/headers"

/**
 * Server client that runs AS the logged-in visitor — respects RLS.
 * Use this for anything where "can the current user see this row?" should be
 * answered by the database (reading their own orders, entitlements, profile).
 *
 * Do NOT use this for webhook handlers or anything that needs to write data
 * on behalf of a user who isn't the one making the request — use
 * `lib/supabase/admin.ts` for that.
 */
export async function createSupabaseServerClient() {
  const cookieStore = await cookies()

  return createServerClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!,
    {
      cookies: {
        getAll() {
          return cookieStore.getAll()
        },
        setAll(cookiesToSet) {
          try {
            cookiesToSet.forEach(({ name, value, options }) =>
              cookieStore.set(name, value, options)
            )
          } catch {
            // setAll is called from a Server Component context in some cases
            // (e.g. middleware refresh) where cookies can't be mutated. Safe
            // to ignore here — the session is still valid for this request.
          }
        },
      },
    }
  )
}
