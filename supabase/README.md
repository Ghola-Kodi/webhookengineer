# Webhook Engineer / RevEng — Supabase Schema

This adds a Postgres schema (via Supabase) for three things that are currently
hardcoded in the Next.js app:

1. **Blog** — currently a static array in `lib/blog-data.ts`. This makes it a
   real CMS table so you (or a future admin UI) can publish/edit posts without
   redeploying.
2. **Portfolio** — currently hardcoded in `app/portfolio/page.tsx`. Same idea:
   projects, tags, and metrics become editable rows.
3. **Products + client space** — the part that didn't exist yet. Pricing tiers
   (`/pricing`) and the Template Pack become real `products`, and a new
   **client space** lets a paying client log in and download what they bought
   — gated by an actual entitlement check, not an honor system.

Everything is plain SQL (no ORM), meant to run as Supabase migrations.

## Files

```
supabase/
  migrations/
    0001_core_schema.sql              -- blog, portfolio, products catalog
    0002_clients_orders_entitlements.sql  -- client profiles, orders, entitlements, download log
    0003_row_level_security.sql       -- RLS policies for all of the above
    0004_storage.sql                  -- Storage bucket + policies for deliverable files
  seed/
    0001_seed_content.sql             -- the real categories/posts/portfolio/products from the live app
```

Run them in that order. If you're using the Supabase CLI:

```bash
supabase db push
# or, against a fresh local Supabase:
supabase db reset
```

If you're pasting into the Supabase SQL Editor directly, run files 0001 → 0004
in order, then the seed file last (seed is optional — it's there to give you
real starting data and to sanity-check the schema against the actual content
already on the site).

## How the pieces fit together

**Blog** is the simplest piece: `blog_categories` → `blog_posts` → optional
`blog_tags` (many-to-many via `blog_post_tags`). A post has a `status`
(`draft`/`published`/`archived`) so you can write without publishing.

**Portfolio** mirrors the three sections on `/portfolio`
(`portfolio_group` enum: `stripe_klaviyo`, `ghl_stripe`,
`marketing_sales_payments`). Metrics (the little stat blocks like "Recovery
Rate: 42%") are their own table rather than a JSON blob, so they stay simple
to query later if you ever want "average recovery rate across all projects."

**Products** is the catalog behind `/pricing` and `/templates` — Stripe Audit,
Dunning Engine, Retention Retainer, Template Pack, Webhook Course, and the
free Checklist all live as rows in one `products` table, distinguished by
`kind` (`one_time` / `subscription` / `free`). `stripe_price_id` /
`stripe_product_id` are there for whenever you wire up real Stripe Checkout —
right now they're nullable so the catalog works before that integration
exists.

**The client space** is the new part:

- `client_profiles` — one row per Supabase Auth user, auto-created by a
  trigger the moment someone signs up (email/password, magic link, or
  Clerk-via-Supabase — doesn't matter which, they all land in `auth.users`).
- `orders` — one row per checkout attempt, mirroring a Stripe
  Checkout Session lifecycle (`pending` → `paid`/`failed`).
- `entitlements` — the actual "can this client download this thing" record.
  Created when an order is marked `paid`. **Revoked, not deleted**, on refund —
  so you keep a clean history instead of silently losing the record of what
  happened.
- `download_events` — optional audit log of actual downloads, separate from
  whether someone *can* download. Useful for "they paid but never came back
  for the file" follow-ups.

The `active_entitlements` view filters out revoked/expired entitlements in one
place, so both app code and RLS policies check the same logic instead of
each reimplementing "is this still valid."

## Access control (the part that actually matters)

Supabase exposes Postgres fairly directly to the browser, so RLS is the real
security boundary — not a formality. The model:

- **Public, logged-out visitors** can read: published blog posts, published
  portfolio projects, and `active` products (draft products like the
  "Coming soon" Webhook Course stay invisible). They **cannot** read
  `product_files` — that table has no public policy at all.
- **A logged-in client** can additionally read: their own `client_profiles`
  row, their own `orders`, their own `entitlements`, and — critically — rows
  in `product_files` for products they currently hold an active entitlement
  for. Lose the entitlement (refund), lose the row visibility, immediately.
- **You (admin)** are identified by a row in a separate `admins` table keyed
  on your Supabase Auth user id, checked via an `is_admin()` function. Admins
  bypass all the read restrictions and are the only ones who can write to
  content tables (`blog_posts`, `portfolio_projects`, `products`, etc.).
  After your first deploy, run:
  ```sql
  insert into admins (id) values ('<your-supabase-auth-user-uuid>');
  ```

**File downloads specifically** go through Supabase Storage, which has its
*own* RLS on `storage.objects` — getting an `entitlements` row right in
Postgres doesn't automatically unlock the file bytes, so `0004_storage.sql`
sets up a matching policy there. The recommended flow:

1. Client clicks "Download" in the client space.
2. Your server route checks `active_entitlements` for that client + product.
3. If entitled, the server (using the **service role key**, which bypasses
   RLS) generates a short-lived signed URL via
   `supabase.storage.from('product-deliverables').createSignedUrl(...)`.
4. The browser fetches that signed URL directly.

The storage policy in `0004_storage.sql` is there as a defense-in-depth
backstop in case you ever call Storage directly from the client SDK instead
of through that server route — it's not the primary mechanism.

## What I tested, concretely

I didn't just lint this for syntax — I stood up a real Postgres 16 instance,
stubbed Supabase's `auth` and `storage` schemas, ran all four migrations plus
the seed file in order, then exercised the RLS as three simulated identities
(an admin and two clients) using Postgres session variables to fake their
JWTs. Specifically confirmed:

- An entitled client sees exactly the files they're entitled to — nothing
  more.
- A client with no entitlement sees zero files, including for the *free*
  checklist (free still requires an entitlement row — see note below).
- Revoking an entitlement immediately removes file visibility for that
  client, with no other changes needed.
- A client cannot see another client's `orders` or `entitlements`.
- A non-admin client's attempt to `INSERT` into `blog_posts` is rejected by
  RLS with a clean policy violation, not a silent no-op.
- An admin sees everything, including the `admins` table itself.
- A fully anonymous, logged-out visitor (no session at all) correctly sees
  published posts, active products, and portfolio projects, while still
  seeing zero `product_files`.
- The `storage.objects` policy independently confirms/denies access in a way
  that matches the `product_files` entitlement check.

One real bug came out of that last anonymous-visitor test: a naive
`auth.uid()` that does `current_setting(...)::uuid` without handling the
"no session" case will throw an error instead of returning `NULL`, which
would break every public page for logged-out visitors. Supabase's real
`auth.uid()` already handles this correctly, but it's worth knowing *why*
it matters if you ever touch that function or write something similar
elsewhere.

## A couple of decisions worth knowing about, in case you want them
different

- **Free products still require an entitlement.** I made the free Revenue
  Audit Checklist go through the same `orders` → `entitlements` flow as paid
  products (just at price $0), rather than special-casing it to be openly
  downloadable. This means you capture a lead (email/signup) before handing
  over the lead magnet, which fits the rest of your funnel — but if you'd
  rather it be a no-login, instant download, that's a one-line change to make
  it a public Storage object instead.
- **`product_files.storage_path` is metadata only** — uploading the actual
  bytes to the `product-deliverables` bucket is a separate manual step (or a
  small admin-upload script) after running these migrations. The seed file's
  two `product_files` rows reference paths that don't have real files behind
  them yet.
- **Blog post `content` in the seed is a placeholder**, not your real article
  bodies. I didn't copy the full markdown out of `lib/blog-data.ts` into the
  seed — that's a one-off migration script you (or I, in a follow-up) can
  write to read that file and `UPDATE blog_posts SET content = ...` per slug.

## Suggested next step

Once you've run this against a real Supabase project and picked Supabase Auth
or Clerk for the login itself, the next piece is the actual Next.js
server-side code: the signed-URL download route, the Stripe webhook handler
that flips `orders.status` to `paid` and inserts the `entitlements` row, and
a simple admin UI (could be as plain as a few server actions gated by
`is_admin()`) for editing blog/portfolio content instead of hand-writing SQL.
Happy to scaffold any of those next.
