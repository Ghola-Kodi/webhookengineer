-- ============================================================================
-- 0003_row_level_security.sql
-- RLS policies. Supabase exposes Postgres fairly directly to the browser via
-- PostgREST, so this is the real access-control layer — not an afterthought.
--
-- Convention used throughout:
--   - "admin" = you (Mathew), identified by a row in `admins` (below).
--   - Public content (published blog posts, published portfolio, active
--     products) is readable by anyone, including anonymous/logged-out visitors.
--   - Client-specific data (orders, entitlements, downloads, profile) is only
--     visible to that client or to admins.
--   - Writes to content tables are admin-only; the public has read-only access.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- ADMIN IDENTITY
-- Simple allow-list keyed on auth.users.id. Add yourself once after creating
-- your Supabase Auth account:
--   insert into admins (id) values ('<your-auth-user-uuid>');
-- ----------------------------------------------------------------------------

create table admins (
  id          uuid primary key references auth.users(id) on delete cascade,
  created_at  timestamptz not null default now()
);

create or replace function is_admin()
returns boolean as $$
  select exists (select 1 from admins where id = auth.uid());
$$ language sql security definer stable;

-- ============================================================================
-- BLOG — public read for published posts, admin-only write
-- ============================================================================

alter table blog_categories enable row level security;
alter table blog_posts enable row level security;
alter table blog_tags enable row level security;
alter table blog_post_tags enable row level security;

create policy "categories are publicly readable"
  on blog_categories for select using (true);

create policy "admins manage categories"
  on blog_categories for all using (is_admin()) with check (is_admin());

create policy "published posts are publicly readable"
  on blog_posts for select
  using (status = 'published' or is_admin());

create policy "admins manage posts"
  on blog_posts for insert with check (is_admin());

create policy "admins update posts"
  on blog_posts for update using (is_admin()) with check (is_admin());

create policy "admins delete posts"
  on blog_posts for delete using (is_admin());

create policy "tags are publicly readable"
  on blog_tags for select using (true);
create policy "admins manage tags"
  on blog_tags for all using (is_admin()) with check (is_admin());

create policy "post_tags are publicly readable"
  on blog_post_tags for select using (true);
create policy "admins manage post_tags"
  on blog_post_tags for all using (is_admin()) with check (is_admin());

-- ============================================================================
-- PORTFOLIO — public read for published projects, admin-only write
-- ============================================================================

alter table portfolio_projects enable row level security;
alter table portfolio_tags enable row level security;
alter table portfolio_project_tags enable row level security;
alter table portfolio_project_metrics enable row level security;

create policy "published projects are publicly readable"
  on portfolio_projects for select
  using (is_published = true or is_admin());

create policy "admins manage projects"
  on portfolio_projects for insert with check (is_admin());
create policy "admins update projects"
  on portfolio_projects for update using (is_admin()) with check (is_admin());
create policy "admins delete projects"
  on portfolio_projects for delete using (is_admin());

create policy "portfolio tags are publicly readable"
  on portfolio_tags for select using (true);
create policy "admins manage portfolio tags"
  on portfolio_tags for all using (is_admin()) with check (is_admin());

create policy "portfolio project_tags are publicly readable"
  on portfolio_project_tags for select using (true);
create policy "admins manage portfolio project_tags"
  on portfolio_project_tags for all using (is_admin()) with check (is_admin());

create policy "metrics are publicly readable"
  on portfolio_project_metrics for select using (true);
create policy "admins manage metrics"
  on portfolio_project_metrics for all using (is_admin()) with check (is_admin());

-- ============================================================================
-- PRODUCTS — public read for active products, admin-only write
-- product_files is NOT publicly readable — that's the whole point. Access is
-- only granted indirectly, through the active_entitlements check below.
-- ============================================================================

alter table products enable row level security;
alter table product_features enable row level security;
alter table product_files enable row level security;

create policy "active products are publicly readable"
  on products for select
  using (status = 'active' or is_admin());

create policy "admins manage products"
  on products for insert with check (is_admin());
create policy "admins update products"
  on products for update using (is_admin()) with check (is_admin());
create policy "admins delete products"
  on products for delete using (is_admin());

create policy "features are publicly readable"
  on product_features for select using (true);
create policy "admins manage features"
  on product_features for all using (is_admin()) with check (is_admin());

-- product_files: visible only to admins and to clients with an active,
-- unrevoked, unexpired entitlement for that file's product.
create policy "admins see all product files"
  on product_files for select using (is_admin());

create policy "entitled clients see their product files"
  on product_files for select
  using (
    exists (
      select 1 from active_entitlements ae
      where ae.product_id = product_files.product_id
        and ae.client_id = auth.uid()
    )
  );

create policy "admins manage product files"
  on product_files for insert with check (is_admin());
create policy "admins update product files"
  on product_files for update using (is_admin()) with check (is_admin());
create policy "admins delete product files"
  on product_files for delete using (is_admin());

-- ============================================================================
-- CLIENT-OWNED DATA — visible only to the owning client or an admin
-- ============================================================================

alter table client_profiles enable row level security;
alter table orders enable row level security;
alter table entitlements enable row level security;
alter table download_events enable row level security;
alter table admins enable row level security;

create policy "clients see their own profile"
  on client_profiles for select using (id = auth.uid() or is_admin());
create policy "clients update their own profile"
  on client_profiles for update using (id = auth.uid()) with check (id = auth.uid());
-- Note: insert happens via the handle_new_auth_user() trigger (security definer),
-- not via direct client insert, so no insert policy is needed for normal signup.
create policy "admins manage all profiles"
  on client_profiles for all using (is_admin()) with check (is_admin());

create policy "clients see their own orders"
  on orders for select using (client_id = auth.uid() or is_admin());
create policy "admins manage orders"
  on orders for insert with check (is_admin());
create policy "admins update orders"
  on orders for update using (is_admin()) with check (is_admin());
-- Orders are typically inserted by a server-side route using the Supabase
-- service role key (bypasses RLS) at Stripe checkout time, not by the client
-- directly — admin policies above cover the dashboard/manual case.

create policy "clients see their own entitlements"
  on entitlements for select using (client_id = auth.uid() or is_admin());
create policy "admins manage entitlements"
  on entitlements for all using (is_admin()) with check (is_admin());

create policy "clients see their own downloads"
  on download_events for select using (client_id = auth.uid() or is_admin());
create policy "clients log their own downloads"
  on download_events for insert with check (client_id = auth.uid());
create policy "admins see all downloads"
  on download_events for select using (is_admin());

-- admins table: only admins can see who the admins are. No public policy at all
-- (default-deny), which is correct — this table should be invisible to clients.
create policy "admins see admin list"
  on admins for select using (is_admin());
