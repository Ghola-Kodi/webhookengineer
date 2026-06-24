-- ============================================================================
-- 0002_clients_orders_entitlements.sql
-- Client space: who can log in, what they bought, what they can download.
-- Auth identity itself lives in Supabase's auth.users — we extend it with a
-- `client_profiles` row (1:1) rather than duplicating auth data.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- CLIENT PROFILES
-- One row per authenticated client, created on first login (see trigger below).
-- ----------------------------------------------------------------------------

create table client_profiles (
  id            uuid primary key references auth.users(id) on delete cascade,
  full_name     text,
  company_name  text,                  -- "Strasan Group Limited", "EdBridge Global", etc.
  phone         text,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);

create trigger client_profiles_set_updated_at
  before update on client_profiles
  for each row execute function set_updated_at();

-- Auto-create a client_profiles row whenever a new Supabase Auth user signs up.
-- Keeps the app from having to remember to do this on every signup path
-- (email/password, magic link, OAuth — all go through auth.users the same way).
create or replace function handle_new_auth_user()
returns trigger as $$
begin
  insert into client_profiles (id, full_name)
  values (new.id, new.raw_user_meta_data ->> 'full_name')
  on conflict (id) do nothing;
  return new;
end;
$$ language plpgsql security definer;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function handle_new_auth_user();

-- ----------------------------------------------------------------------------
-- ORDERS
-- One row per checkout attempt. Mirrors a Stripe PaymentIntent/Checkout
-- Session lifecycle. Kept separate from "entitlements" below so refunds/
-- failures don't require deleting access records — just revoking them.
-- ----------------------------------------------------------------------------

create table orders (
  id                        uuid primary key default gen_random_uuid(),
  client_id                 uuid not null references client_profiles(id) on delete restrict,
  product_id                uuid not null references products(id) on delete restrict,
  status                    order_status not null default 'pending',
  amount_cents              int not null,
  currency                  text not null default 'usd',
  stripe_checkout_session_id text,
  stripe_payment_intent_id   text,
  stripe_subscription_id     text,        -- populated for 'subscription' kind products (Retention Retainer)
  created_at                timestamptz not null default now(),
  updated_at                timestamptz not null default now()
);

create index orders_client_idx on orders (client_id);
create index orders_product_idx on orders (product_id);
create index orders_status_idx on orders (status);
create unique index orders_stripe_checkout_session_idx
  on orders (stripe_checkout_session_id) where stripe_checkout_session_id is not null;

create trigger orders_set_updated_at
  before update on orders
  for each row execute function set_updated_at();

-- ----------------------------------------------------------------------------
-- ENTITLEMENTS
-- The actual "this client can access this product's files" record.
-- Created when an order is marked 'paid' (via webhook handler in app code);
-- revoked (not deleted) on refund so history is preserved.
-- For subscriptions (Retention Retainer), `expires_at` is refreshed each
-- billing cycle by the Stripe subscription webhook handler.
-- ----------------------------------------------------------------------------

create table entitlements (
  id            uuid primary key default gen_random_uuid(),
  client_id     uuid not null references client_profiles(id) on delete cascade,
  product_id    uuid not null references products(id) on delete cascade,
  order_id      uuid references orders(id) on delete set null,
  granted_at    timestamptz not null default now(),
  expires_at    timestamptz,              -- null = perpetual access (one_time products)
  revoked_at    timestamptz,              -- set on refund/cancellation; null = active
  created_at    timestamptz not null default now()
);

-- A client should only have one active entitlement row per product at a time.
create unique index entitlements_client_product_active_idx
  on entitlements (client_id, product_id)
  where revoked_at is null;

create index entitlements_client_idx on entitlements (client_id);

-- Convenience view: "what can this client actually download right now"
-- Filters out revoked and expired entitlements in one place so app code
-- and RLS policies don't have to repeat that logic.
create view active_entitlements as
select e.*
from entitlements e
where e.revoked_at is null
  and (e.expires_at is null or e.expires_at > now());

-- ----------------------------------------------------------------------------
-- DOWNLOAD LOG
-- Optional but useful: track when a client actually pulls a file, separate
-- from whether they're entitled to. Helps you see "they paid but never
-- downloaded" (good for a follow-up email) vs. abuse patterns.
-- ----------------------------------------------------------------------------

create table download_events (
  id                uuid primary key default gen_random_uuid(),
  client_id         uuid not null references client_profiles(id) on delete cascade,
  product_file_id   uuid not null references product_files(id) on delete cascade,
  entitlement_id    uuid references entitlements(id) on delete set null,
  downloaded_at     timestamptz not null default now(),
  ip_address        inet
);

create index download_events_client_idx on download_events (client_id, downloaded_at desc);
