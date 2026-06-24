-- ============================================================================
-- 0005_stripe_webhook_events.sql
-- Idempotency log for processed Stripe webhook events.
--
-- Stripe retries webhook deliveries for up to 3 days on failure, and can
-- occasionally deliver the same event twice even on success (their docs
-- explicitly say "your endpoint should handle duplicate events"). Without
-- this table, a single payment_failed event redelivered during a flaky
-- deploy could grant a duplicate entitlement, double-count a metric, etc.
--
-- The webhook handler inserts the event id here BEFORE doing any side
-- effects, using the unique constraint as the dedup lock. If the insert
-- fails on conflict, the handler returns 200 immediately without
-- reprocessing — Stripe sees success either way, which is correct: it
-- already succeeded the first time.
-- ============================================================================

create table stripe_webhook_events (
  id            text primary key,        -- Stripe's evt_... id, used as-is, not a generated uuid
  event_type    text not null,
  processed_at  timestamptz not null default now()
);

-- This table is written only by the webhook handler (service role), never
-- read or written by client code, so RLS stays enabled with no policies —
-- the default-deny posture is correct here.
alter table stripe_webhook_events enable row level security;
