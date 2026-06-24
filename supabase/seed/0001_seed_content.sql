-- ============================================================================
-- seed/0001_seed_content.sql
-- Seeds the schema with the real content structure already live on
-- webhookengineer.com (RevEng), so the schema can be validated against
-- actual data shapes rather than synthetic placeholders.
--
-- NOTE on blog post `content`: full article bodies are NOT copied here —
-- only slug/title/excerpt/category/date/read_time/featured, which is the
-- metadata needed to validate the schema. Migrate full post content
-- separately (e.g. a one-off script reading lib/blog-data.ts) so this seed
-- file stays small and reviewable.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- BLOG CATEGORIES
-- ----------------------------------------------------------------------------

insert into blog_categories (name, slug, sort_order) values
  ('Revenue Recovery',    'revenue-recovery',     1),
  ('Stripe Setup',        'stripe-setup',         2),
  ('Klaviyo Integration', 'klaviyo-integration',  3),
  ('GHL Integration',     'ghl-integration',      4),
  ('Dunning',             'dunning',              5),
  ('Revenue Engineering', 'revenue-engineering',  6);

-- ----------------------------------------------------------------------------
-- BLOG POSTS
-- (content column holds a short placeholder — replace via migration script
-- that reads the full markdown out of lib/blog-data.ts)
-- ----------------------------------------------------------------------------

insert into blog_posts (slug, title, excerpt, content, category_id, status, featured, read_time_mins, published_at)
select
  v.slug, v.title, v.excerpt, 'placeholder — migrate full content from lib/blog-data.ts', c.id,
  'published', v.featured, v.read_time_mins, v.published_at
from (
  values
    ('involuntary-churn-silent-revenue-killer',
     'Involuntary Churn: The Silent Revenue Killer Hiding in Your Payment Stack',
     'Most SaaS companies lose 5-10% of MRR to failed payments. Learn how to identify, measure, and recover involuntary churn before it compounds into a growth ceiling.',
     'Revenue Recovery', true, 8, '2026-02-24'::timestamptz),
    ('stripe-billing-setup-saas-guide',
     'The Definitive Stripe Billing Setup Guide for SaaS Companies',
     'A step-by-step walkthrough of configuring Stripe for subscription billing, including webhook setup, retry logic, and the settings most companies get wrong.',
     'Stripe Setup', true, 12, '2026-02-17'::timestamptz),
    ('stripe-klaviyo-integration-revenue-flows',
     'Connecting Stripe to Klaviyo: Revenue-Driven Email Flows That Convert',
     'How to wire Stripe webhook events into Klaviyo flows for recovery, retention, and expansion revenue campaigns.',
     'Klaviyo Integration', false, 10, '2026-02-10'::timestamptz),
    ('ghl-stripe-integration-agency-guide',
     'GHL + Stripe: Building Payment Automations for Agencies and Service Businesses',
     'A practical guide to syncing Stripe payment events into GoHighLevel pipelines, alerts, and client-facing automations.',
     'GHL Integration', false, 9, '2026-02-03'::timestamptz),
    ('dunning-management-best-practices',
     'Dunning Management: The Complete Playbook for Recovering Failed Payments',
     'Everything from retry schedules to multi-channel recovery sequences, laid out as a repeatable playbook.',
     'Dunning', false, 11, '2026-01-27'::timestamptz),
    ('revenue-engineering-unified-data-model',
     'Revenue Engineering: Why Your Marketing, Sales, and Payment Data Need a Unified Model',
     'Why treating marketing, sales, and payments as one system — not three — is the foundation of real revenue engineering.',
     'Revenue Engineering', false, 10, '2026-01-20'::timestamptz)
) as v(slug, title, excerpt, category_name, featured, read_time_mins, published_at)
join blog_categories c on c.name = v.category_name;

-- ----------------------------------------------------------------------------
-- PORTFOLIO PROJECTS
-- ----------------------------------------------------------------------------

insert into portfolio_projects (slug, group_key, title, description, icon_name, sort_order) values
  ('failed-payment-recovery-flow', 'stripe_klaviyo',
   'Failed Payment Recovery Flow',
   'Built a 4-step Klaviyo email sequence triggered by Stripe invoice.payment_failed webhooks. Includes smart segmentation by failure reason and personalized recovery CTAs.',
   'Mail', 1),
  ('pre-expiration-card-update-campaign', 'stripe_klaviyo',
   'Pre-Expiration Card Update Campaign',
   'Automated card expiration detection that queries Stripe customer objects monthly and pushes at-risk profiles to Klaviyo for a 3-touch update sequence.',
   'CreditCard', 2),
  ('expansion-revenue-trigger-system', 'stripe_klaviyo',
   'Expansion Revenue Trigger System',
   'Monitors Stripe metered billing usage approaching plan limits and triggers Klaviyo upsell flows, with plan data pulled dynamically from the Stripe product catalog.',
   'TrendingUp', 3),
  ('post-purchase-onboarding-reinforcement', 'stripe_klaviyo',
   'Post-Purchase Onboarding Reinforcement',
   'Payment-confirmed onboarding sequence triggered by invoice.payment_succeeded on first subscription charge.',
   'ShoppingCart', 4),
  ('automated-invoicing-pipeline-sync', 'ghl_stripe',
   'Automated Invoicing & Pipeline Sync',
   'Custom webhook bridge that transforms Stripe payment events into GHL API calls, auto-advancing pipeline stages and triggering fulfillment workflows.',
   'Zap', 1),
  ('payment-failure-recovery-workflow', 'ghl_stripe',
   'Payment Failure Recovery Workflow',
   'GHL tags and multi-step SMS + email recovery sequence triggered by Stripe payment failures, with account manager alerts and full activity logging.',
   'RefreshCcw', 2),
  ('renewal-engagement-scoring', 'ghl_stripe',
   'Renewal Engagement Scoring',
   'Pre-renewal automation that checks GHL engagement scores before Stripe processes subscription renewal, routing accounts to retention or upsell workflows.',
   'Users', 3),
  ('revenue-dashboard-for-agencies', 'ghl_stripe',
   'Revenue Dashboard for Agencies',
   'Custom reporting dashboard combining GHL custom fields and Stripe data: MRR by pipeline stage, payment success/failure rates, churn by acquisition source.',
   'BarChart3', 4),
  ('unified-revenue-data-model', 'marketing_sales_payments',
   'Unified Revenue Data Model',
   'End-to-end data architecture connecting Klaviyo acquisition data, GHL/CRM pipeline events, and Stripe payment health into a single queryable model.',
   'Database', 1),
  ('cac-to-ltv-pipeline-attribution', 'marketing_sales_payments',
   'CAC-to-LTV Pipeline Attribution',
   'Connects marketing acquisition cost to actual Stripe collected revenue per cohort, identifying channels that attract high-churn subscribers.',
   'Globe', 2),
  ('webhook-orchestration-layer', 'marketing_sales_payments',
   'Webhook Orchestration Layer',
   'Centralized webhook middleware ingesting events from Stripe, Klaviyo, and GHL, normalizing them into a standard schema with idempotent processing and dead letter queues.',
   'Webhook', 3),
  ('dunning-engine-setup-optimization', 'marketing_sales_payments',
   'Dunning Engine Setup & Optimization',
   'Full-stack dunning engine: Stripe retry configuration, failure-type routing, Klaviyo recovery sequences, GHL alerts, and graceful service degradation.',
   'Settings', 4);

-- Metrics for a couple of representative projects (extend for the rest as needed)
insert into portfolio_project_metrics (project_id, label, value, sort_order)
select p.id, m.label, m.value, m.sort_order
from portfolio_projects p
join (
  values
    ('failed-payment-recovery-flow', 'Recovery Rate', '42%', 1),
    ('failed-payment-recovery-flow', 'Revenue Saved', '$18K/mo', 2),
    ('pre-expiration-card-update-campaign', 'Churn Prevented', '40%', 1),
    ('pre-expiration-card-update-campaign', 'Cards Updated', '850/mo', 2),
    ('dunning-engine-setup-optimization', 'Payment Recovery', '52%', 1),
    ('dunning-engine-setup-optimization', 'Revenue Saved', '$47K/mo', 2)
) as m(slug, label, value, sort_order) on m.slug = p.slug;

-- ----------------------------------------------------------------------------
-- PORTFOLIO TAGS (a representative subset, matched to the recovery flow project)
-- ----------------------------------------------------------------------------

insert into portfolio_tags (name) values
  ('Webhooks'), ('Klaviyo Flows'), ('Dunning'), ('Email Automation');

insert into portfolio_project_tags (project_id, tag_id)
select p.id, t.id
from portfolio_projects p
join portfolio_tags t on t.name in ('Webhooks', 'Klaviyo Flows', 'Dunning', 'Email Automation')
where p.slug = 'failed-payment-recovery-flow';

-- ----------------------------------------------------------------------------
-- PRODUCTS (catalog from /pricing)
-- ----------------------------------------------------------------------------

insert into products (slug, name, description, kind, status, price_cents, billing_period, is_popular, sort_order) values
  ('stripe-audit', 'Stripe Audit',
   'Comprehensive analysis of your Stripe configuration, webhook architecture, and dunning gaps. Delivered as a prioritized action plan.',
   'one_time', 'active', 180000, null, false, 1),
  ('dunning-engine', 'Dunning Engine',
   'Full dunning system build: Stripe retry configuration, multi-channel recovery flows, webhook architecture, and Klaviyo/GHL integration.',
   'one_time', 'active', 290000, null, true, 2),
  ('retention-retainer', 'Retention Retainer',
   'Ongoing optimization of your revenue recovery system. Monthly analysis, A/B testing, and continuous improvement of recovery rates.',
   'subscription', 'active', 95000, 'month', false, 3),
  ('dunning-template-pack', 'Dunning Email Template Pack',
   '4 battle-tested dunning email templates (Day 1, Day 3, Day 7, Smart Retry) with subject lines, copy, and webhook trigger specs.',
   'one_time', 'active', 19700, null, false, 4),
  ('stripe-webhook-course', 'Stripe Webhook Course',
   'Deep-dive course on Stripe webhook architecture: event handling, idempotency, retry logic, and production-grade payment integrations.',
   'one_time', 'draft', 99700, null, false, 5),  -- "Coming soon" in the app → draft, not active
  ('revenue-audit-checklist', 'Revenue Audit Checklist',
   '20-point self-assessment checklist for SaaS founders to identify the biggest revenue leaks in their Stripe setup and integration architecture.',
   'free', 'active', 0, null, false, 6);

insert into product_features (product_id, label, sort_order)
select p.id, f.label, f.sort_order
from products p
join (
  values
    ('stripe-audit', 'Full webhook event analysis', 1),
    ('stripe-audit', 'Dunning gap identification', 2),
    ('stripe-audit', 'Retry schedule audit', 3),
    ('stripe-audit', 'Payment method health assessment', 4),
    ('stripe-audit', 'Revenue leakage quantification', 5),
    ('stripe-audit', 'Prioritized 30-point action plan', 6),
    ('stripe-audit', '7-day delivery', 7),
    ('dunning-engine', 'Everything in Stripe Audit', 1),
    ('dunning-engine', 'Smart retry schedule configuration', 2),
    ('dunning-engine', '3 custom recovery email templates', 3),
    ('dunning-engine', 'Idempotent webhook handler setup', 4),
    ('dunning-engine', 'Klaviyo or GHL flow integration', 5),
    ('dunning-engine', 'Pre-dunning card expiration alerts', 6),
    ('dunning-engine', 'Failure-type routing logic', 7),
    ('dunning-engine', 'Recovery rate dashboard', 8),
    ('dunning-engine', '14-day delivery', 9),
    ('retention-retainer', 'Monthly recovery rate analysis', 1),
    ('retention-retainer', 'Dunning email A/B testing', 2),
    ('retention-retainer', 'Retry schedule optimization', 3),
    ('retention-retainer', 'Payment health monitoring', 4),
    ('retention-retainer', 'Integration maintenance', 5),
    ('retention-retainer', 'Monthly revenue impact report', 6),
    ('retention-retainer', 'Priority Slack support', 7),
    ('retention-retainer', 'Quarterly strategy review', 8)
) as f(slug, label, sort_order) on f.slug = p.slug;

-- ----------------------------------------------------------------------------
-- PRODUCT FILES (placeholder metadata — upload real files to Storage,
-- then update storage_path to match)
-- ----------------------------------------------------------------------------

insert into product_files (product_id, file_name, storage_path, content_type, version, sort_order)
select p.id, 'dunning-template-pack.pdf', 'template-pack/v1/dunning-template-pack.pdf', 'application/pdf', 'v1', 1
from products p where p.slug = 'dunning-template-pack';

insert into product_files (product_id, file_name, storage_path, content_type, version, sort_order)
select p.id, 'revenue-audit-checklist.pdf', 'checklist/v1/revenue-audit-checklist.pdf', 'application/pdf', 'v1', 1
from products p where p.slug = 'revenue-audit-checklist';
