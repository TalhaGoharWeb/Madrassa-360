-- ═══════════════════════════════════════════════════════════════
-- Madrasa-360 SaaS — Migration 063: updated_at gaps (REG-P3-025 /
-- B-DB-008, F13 remainder)
--
-- PROBLEM: F13 (updated_at maintenance) was closed for most tables
-- but left gaps, verified against the defining migrations:
--   * licenses, tenant_subscriptions, license_plans (011) have NO
--     updated_at column at all — only created_at. Any UPDATE to a
--     license or subscription leaves no timestamp trace, and the
--     sync engine's "updated since" logic cannot see the change.
--   * notification_preferences, notification_device_tokens (017)
--     and platform_config (018) HAVE the updated_at column but NO
--     trigger maintains it — the column freezes at its INSERT value
--     (now()) forever, which is worse than absent: readers trust a
--     stale timestamp.
--
-- FIX: add the missing columns (NOT NULL DEFAULT now(), so existing
-- rows backfill with the migration time) and attach the shared
-- public.set_updated_at() BEFORE UPDATE trigger (001) to all six
-- tables. DROP TRIGGER IF EXISTS first: idempotent on re-run.
--
-- Out of scope: notification_preferences / device_tokens UPDATEs
-- made through the client are still governed by their 017 RLS
-- policies; this migration only stamps the time, it does not widen
-- who may write.
--
-- Idempotent: ADD COLUMN IF NOT EXISTS / DROP TRIGGER IF EXISTS /
-- CREATE TRIGGER. Safe to re-run.
-- ═══════════════════════════════════════════════════════════════


-- ── (a) licensing tables: add the missing column ────────────────
ALTER TABLE public.licenses
  ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ NOT NULL DEFAULT now();

ALTER TABLE public.tenant_subscriptions
  ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ NOT NULL DEFAULT now();

ALTER TABLE public.license_plans
  ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ NOT NULL DEFAULT now();


-- ── (b) triggers on all six tables ─────────────────────────────
DROP TRIGGER IF EXISTS licenses_set_updated_at ON public.licenses;
CREATE TRIGGER licenses_set_updated_at
  BEFORE UPDATE ON public.licenses
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS tenant_subscriptions_set_updated_at ON public.tenant_subscriptions;
CREATE TRIGGER tenant_subscriptions_set_updated_at
  BEFORE UPDATE ON public.tenant_subscriptions
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS license_plans_set_updated_at ON public.license_plans;
CREATE TRIGGER license_plans_set_updated_at
  BEFORE UPDATE ON public.license_plans
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS notification_preferences_set_updated_at ON public.notification_preferences;
CREATE TRIGGER notification_preferences_set_updated_at
  BEFORE UPDATE ON public.notification_preferences
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS notification_device_tokens_set_updated_at ON public.notification_device_tokens;
CREATE TRIGGER notification_device_tokens_set_updated_at
  BEFORE UPDATE ON public.notification_device_tokens
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS platform_config_set_updated_at ON public.platform_config;
CREATE TRIGGER platform_config_set_updated_at
  BEFORE UPDATE ON public.platform_config
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


-- ── ledger ───────────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version) VALUES ('063_updated_at_gaps')
ON CONFLICT DO NOTHING;
