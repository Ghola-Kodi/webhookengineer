-- ============================================================================
-- 0001_core_schema.sql
-- Webhook Engineer / RevEng — core content schema
-- Covers: blog (CMS), portfolio (CMS), products & pricing (catalog)
-- Auth: Supabase Auth (auth.users) — referenced, not redefined here.
-- ============================================================================

create extension if not exists "pgcrypto"; -- gen_random_uuid()
create extension if not exists "citext"; -- case-insensitive emails/slugs where useful

-- ----------------------------------------------------------------------------
-- ENUMS
-- ----------------------------------------------------------------------------

create type post_status as enum ('draft', 'published', 'archived');

create type portfolio_group as enum (
  'stripe_klaviyo',
  'ghl_stripe',
  'marketing_sales_payments'
);

create type product_kind as enum (
  'one_time',       -- e.g. Stripe Audit, Dunning Engine build, Template Pack
  'subscription',   -- e.g. Retention Retainer
  'free'            -- e.g. Revenue Audit Checklist
);

create type product_status as enum ('draft', 'active', 'archived');

create type order_status as enum (
  'pending',         -- checkout started, awaiting Stripe confirmation
  'paid',
  'failed',
  'refunded',
  'canceled'
);

-- ----------------------------------------------------------------------------
-- updated_at trigger helper (reused by every table below)
-- ----------------------------------------------------------------------------

create or replace function set_updated_at()
returns trigger as $$
begin
  new.updated_at = now();
  return new;
end;
$$ language plpgsql;

-- ============================================================================
-- BLOG
-- ============================================================================

create table blog_categories (
  id            uuid primary key default gen_random_uuid(),
  name          text not null unique,            -- "Revenue Recovery", "Stripe Setup", ...
  slug          text not null unique,            -- "revenue-recovery"
  sort_order    int not null default 0,
  created_at    timestamptz not null default now()
);

create table blog_posts (
  id              uuid primary key default gen_random_uuid(),
  slug            text not null unique,
  title           text not null,
  excerpt         text not null,
  content         text not null,                  -- markdown, matches current lib/blog-data.ts shape
  category_id     uuid references blog_categories(id) on delete set null,
  status          post_status not null default 'draft',
  featured        boolean not null default false,
  read_time_mins  int,                             -- store the number; render "8 min read" in the app
  cover_image_url text,
  author_name     text not null default 'Mathew',  -- denormalized; fine for a single-author blog
  published_at    timestamptz,                      -- null until status = 'published'
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);

create index blog_posts_status_published_idx
  on blog_posts (status, published_at desc);
create index blog_posts_category_idx
  on blog_posts (category_id);
create index blog_posts_featured_idx
  on blog_posts (featured) where featured = true;

create trigger blog_posts_set_updated_at
  before update on blog_posts
  for each row execute function set_updated_at();

-- Free-form tags (separate from category — category-data.ts has one category per
-- post today, but tags give you room to grow without a schema change).
create table blog_tags (
  id    uuid primary key default gen_random_uuid(),
  name  text not null unique,
  slug  text not null unique
);

create table blog_post_tags (
  post_id  uuid not null references blog_posts(id) on delete cascade,
  tag_id   uuid not null references blog_tags(id) on delete cascade,
  primary key (post_id, tag_id)
);

-- ============================================================================
-- PORTFOLIO
-- ============================================================================

create table portfolio_projects (
  id              uuid primary key default gen_random_uuid(),
  slug            text not null unique,
  group_key       portfolio_group not null,         -- matches the 3 sections on /portfolio
  title           text not null,
  description     text not null,
  icon_name       text,                              -- lucide-react icon name, e.g. "Mail"
  sort_order      int not null default 0,
  is_published    boolean not null default true,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);

create index portfolio_projects_group_idx
  on portfolio_projects (group_key, sort_order);

create trigger portfolio_projects_set_updated_at
  before update on portfolio_projects
  for each row execute function set_updated_at();

create table portfolio_tags (
  id      uuid primary key default gen_random_uuid(),
  name    text not null unique                       -- "Webhooks", "Klaviyo Flows", ...
);

create table portfolio_project_tags (
  project_id  uuid not null references portfolio_projects(id) on delete cascade,
  tag_id      uuid not null references portfolio_tags(id) on delete cascade,
  primary key (project_id, tag_id)
);

-- Metrics are structured separately rather than as a JSON blob so they can be
-- queried/aggregated later (e.g. "average recovery rate across all projects").
create table portfolio_project_metrics (
  id          uuid primary key default gen_random_uuid(),
  project_id  uuid not null references portfolio_projects(id) on delete cascade,
  label       text not null,     -- "Recovery Rate"
  value       text not null,     -- "42%"  (kept as text: mixes %, $, counts, "Eliminated")
  sort_order  int not null default 0
);

create index portfolio_project_metrics_project_idx
  on portfolio_project_metrics (project_id);

-- ============================================================================
-- PRODUCTS & PRICING
-- (Stripe Audit, Dunning Engine, Retention Retainer, Template Pack, Webhook
-- Course, Revenue Audit Checklist — all live here as one catalog.)
-- ============================================================================

create table products (
  id                uuid primary key default gen_random_uuid(),
  slug              text not null unique,
  name              text not null,
  description       text not null,
  kind              product_kind not null,
  status            product_status not null default 'draft',
  price_cents       int not null default 0,          -- 0 for free products
  currency          text not null default 'usd',
  billing_period    text,                              -- 'month' for retainer, null otherwise
  is_popular        boolean not null default false,    -- "Dunning Engine" has the popular badge today
  stripe_price_id   text,                              -- Stripe Price ID once wired to real checkout
  stripe_product_id text,
  sort_order        int not null default 0,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now()
);

create unique index products_stripe_price_id_idx
  on products (stripe_price_id) where stripe_price_id is not null;

create trigger products_set_updated_at
  before update on products
  for each row execute function set_updated_at();

create table product_features (
  id          uuid primary key default gen_random_uuid(),
  product_id  uuid not null references products(id) on delete cascade,
  label       text not null,     -- "Full webhook event analysis"
  sort_order  int not null default 0
);

create index product_features_product_idx
  on product_features (product_id);

-- ============================================================================
-- DOWNLOADABLE DELIVERABLES
-- The actual files behind a product (e.g. the Template Pack PDF, the Revenue
-- Audit Checklist). Stored in Supabase Storage; this table is metadata only.
-- A product can have multiple files (e.g. 4 template HTML files + 1 PDF guide).
-- ============================================================================

create table product_files (
  id              uuid primary key default gen_random_uuid(),
  product_id      uuid not null references products(id) on delete cascade,
  file_name       text not null,                 -- "dunning-template-pack.pdf"
  storage_bucket  text not null default 'product-deliverables',
  storage_path    text not null,                 -- path inside the bucket, e.g. "template-pack/v2/pack.pdf"
  content_type    text,
  size_bytes       bigint,
  version         text not null default 'v1',    -- lets you ship updates without losing history
  sort_order      int not null default 0,
  created_at      timestamptz not null default now()
);

create index product_files_product_idx
  on product_files (product_id, version);

comment on table product_files is
  'Metadata for files in Supabase Storage. The actual bytes live in storage_bucket/storage_path. '
  'Access is gated via signed URLs generated server-side after verifying entitlement, not via public bucket access.';
