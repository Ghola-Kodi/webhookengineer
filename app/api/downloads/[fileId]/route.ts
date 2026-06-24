import { NextResponse } from "next/server"
import { createSupabaseServerClient } from "@/lib/supabase/server"
import { createSupabaseAdminClient } from "@/lib/supabase/admin"

/**
 * GET /api/downloads/[fileId]
 *
 * fileId = the `product_files.id` (uuid) the client wants to download.
 *
 * Flow:
 *   1. Identify the requester via their own session (RLS-respecting client).
 *   2. Independently re-check `active_entitlements` ourselves rather than
 *      relying solely on the product_files RLS policy — this route is the
 *      enforcement point, and the DB policy is the backstop, not the other
 *      way around. Belt and suspenders: if either layer is ever loosened by
 *      mistake, the other still holds.
 *   3. Use the SERVICE ROLE client to generate a short-lived signed URL
 *      (60 seconds) — the actual file bytes are never proxied through this
 *      server, just the URL.
 *   4. Log the download event, then redirect the browser straight to the
 *      signed URL.
 */
export async function GET(
  request: Request,
  { params }: { params: Promise<{ fileId: string }> }
) {
  const { fileId } = await params

  const supabase = await createSupabaseServerClient()
  const { data: authData } = await supabase.auth.getUser()
  const user = authData?.user

  if (!user) {
    return NextResponse.json(
      { error: "You must be logged in to download this file." },
      { status: 401 }
    )
  }

  const admin = createSupabaseAdminClient()

  // Look up the file and, in the same query, confirm an active entitlement
  // exists for this client + the file's product. Using the admin client
  // here is deliberate: we want one authoritative check we control directly,
  // not a result shaped by whatever RLS policy happens to be active.
  const { data: file, error: fileError } = await admin
    .from("product_files")
    .select("id, file_name, storage_bucket, storage_path, product_id")
    .eq("id", fileId)
    .single()

  if (fileError || !file) {
    return NextResponse.json({ error: "File not found." }, { status: 404 })
  }

  const { data: entitlement, error: entitlementError } = await admin
    .from("active_entitlements")
    .select("id")
    .eq("client_id", user.id)
    .eq("product_id", file.product_id)
    .maybeSingle()

  if (entitlementError) {
    return NextResponse.json(
      { error: "Could not verify access. Please try again." },
      { status: 500 }
    )
  }

  if (!entitlement) {
    return NextResponse.json(
      { error: "You don't have access to this file." },
      { status: 403 }
    )
  }

  const { data: signedUrlData, error: signError } = await admin.storage
    .from(file.storage_bucket)
    .createSignedUrl(file.storage_path, 60) // seconds — long enough for a redirect + fetch, no longer

  if (signError || !signedUrlData?.signedUrl) {
    console.error("Failed to create signed URL for", file.storage_path, signError)
    return NextResponse.json(
      { error: "Could not generate a download link. Please try again." },
      { status: 500 }
    )
  }

  // Fire-and-forget audit log — a failure here shouldn't block the download
  // itself, just gets logged for later investigation.
  const { error: logError } = await admin.from("download_events").insert({
    client_id: user.id,
    product_file_id: file.id,
    entitlement_id: entitlement.id,
    ip_address: request.headers.get("x-forwarded-for")?.split(",")[0]?.trim() ?? null,
  })
  if (logError) {
    console.error("Failed to log download event for file", file.id, logError)
  }

  return NextResponse.redirect(signedUrlData.signedUrl)
}
