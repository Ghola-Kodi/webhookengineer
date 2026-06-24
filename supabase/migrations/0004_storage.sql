-- ============================================================================
-- 0004_storage.sql
-- Supabase Storage bucket + policies for downloadable product deliverables.
--
-- IMPORTANT: storage.objects RLS is separate from your app-table RLS in
-- 0003. Having an entitlement row in Postgres does NOT automatically let
-- someone fetch the file bytes — you need a matching policy here too.
--
-- Two valid approaches; this file sets up Approach A (signed URLs from a
-- private bucket), which is the safer default. Approach B is noted at the
-- bottom for when/if you want it.
-- ============================================================================

-- Bucket is PRIVATE (public = false). Nothing is fetchable by a bare URL —
-- every download must go through a signed URL your server generates after
-- checking `active_entitlements`.
insert into storage.buckets (id, name, public)
values ('product-deliverables', 'product-deliverables', false)
on conflict (id) do nothing;

-- ----------------------------------------------------------------------------
-- APPROACH A (recommended, set up below): private bucket + signed URLs
--
-- Flow:
--   1. Client requests a download (e.g. clicks "Download Template Pack").
--   2. Your server route checks `active_entitlements` for that client+product.
--   3. If entitled, server calls supabase.storage.from(...).createSignedUrl(...)
--      using the SERVICE ROLE key (bypasses these policies entirely) and
--      returns a short-lived URL (e.g. 60s) to the browser.
--   4. Browser fetches the signed URL directly from Storage.
--
-- Because the signed URL is generated server-side with the service role key,
-- the policies below mostly exist as a defense-in-depth backstop for any
-- direct client-side Storage SDK calls (e.g. if you ever query storage.objects
-- with the user's own session instead of going through your server route).
-- ----------------------------------------------------------------------------

create policy "admins manage deliverable files"
  on storage.objects for all
  using (bucket_id = 'product-deliverables' and is_admin())
  with check (bucket_id = 'product-deliverables' and is_admin());

-- Allows an entitled client to read an object directly via the Storage API
-- using their own session, as a fallback to the signed-URL flow above.
-- Path convention assumed: storage_path stored in product_files matches the
-- actual object path in the bucket (e.g. "template-pack/v2/pack.pdf").
create policy "entitled clients read their deliverable files"
  on storage.objects for select
  using (
    bucket_id = 'product-deliverables'
    and exists (
      select 1
      from product_files pf
      join active_entitlements ae on ae.product_id = pf.product_id
      where pf.storage_path = storage.objects.name
        and ae.client_id = auth.uid()
    )
  );

-- ----------------------------------------------------------------------------
-- APPROACH B (alternative, not enabled here): public bucket + obscure paths
-- Set `public = true` on the bucket and rely on unguessable UUID-based file
-- paths instead of RLS. Simpler, but anyone with a leaked link gets the file
-- forever, and you lose per-client download auditing. Not recommended for
-- paid deliverables — left here only as a documented alternative.
-- ----------------------------------------------------------------------------
