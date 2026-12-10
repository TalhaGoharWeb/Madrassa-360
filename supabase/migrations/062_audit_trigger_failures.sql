-- ═══════════════════════════════════════════════════════════════
-- Madrasa-360 SaaS — Migration 062: audit trigger failure surfacing
-- + extended coverage (REG-P3-024 / B-DB-007)
--
-- PROBLEM (043): audit_all_writes() caught every failure with
-- EXCEPTION WHEN OTHERS, emitted one RAISE WARNING, and returned —
-- the write went through with NO audit row and NO durable trace.
-- A WARNING in the Postgres log is not an auditable record: nobody
-- watches it, it rotates away, and a systematic audit outage (e.g.
-- audit_logs disk pressure, a bad payload shape on one table) would
-- look exactly like a healthy system. Only 5 tables were covered
-- (students, staff, attendance, results, classes) — finance writes,
-- membership/role writes, licensing and platform-config writes left
-- no trigger audit trail at all.
--
-- FIX (two parts, both in this file):
--
--   (a) SURFACE, never silently swallow. The exception handler now
--       writes a durable row to the new public.audit_failures table
--       (table, operation, tenant, record id, error text) before the
--       WARNING. The failure-log insert runs in its own nested
--       BEGIN/EXCEPTION block so a failure OF the failure-log still
--       cannot block the observed write — the deliberate 043 safety
--       property ("an audit outage must not become a
--       school-operations outage") is preserved; what changes is
--       that the outage is now countable and queryable instead of
--       invisible. A platform admin can SELECT audit_failures and
--       see exactly which writes went unaudited. (Caveat, by
--       design: the failure row lives in the same transaction as the
--       observed write, so if that transaction later rolls back, the
--       failure row rolls back with it — a rolled-back write needs
--       no audit row.)
--       audit_failures is RLS-enabled with a platform-admin-only
--       SELECT policy and NO write policies (mirroring audit_logs in
--       012): only the SECURITY DEFINER trigger writes it.
--
--   (b) EXTEND coverage from 5 tables to every write-sensitive
--       table: finance (fees, invoices, payments, expenses, income,
--       transactions, refunds, discounts, scholarships, allocations,
--       receipt sequences, accounts), access control (user_accounts,
--       tenant_memberships, tenant roles/permissions, roles,
--       permissions, delegations, overrides), platform (tenants,
--       settings, modules, licenses, subscriptions, plans,
--       platform_config, platform_admins, super_admins, catalog,
--       app_roles), notifications, and academic support tables.
--       Deliberately NOT covered: audit_logs and audit_failures
--       themselves (self-reference), schema_migrations (the ledger —
--       a trigger there would fire inside migration runs),
--       edge_rate_limits (high-volume infra bookkeeping) and
--       sync_applied_ops (high-volume sync bookkeeping; auditing it
--       would double sync write volume for noise).
--       Triggers are installed by a DO block that checks
--       information_schema first, so the migration is safe on a
--       database where any listed table is absent, and idempotent on
--       re-run.
--
-- Idempotent: CREATE OR REPLACE (function), CREATE TABLE IF NOT
-- EXISTS, DROP TRIGGER IF EXISTS inside the DO loop. Safe to re-run.
-- ═══════════════════════════════════════════════════════════════


-- ── (a1) audit_failures table ────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.audit_failures (
  id            UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
  table_name    TEXT        NOT NULL,
  operation     TEXT        NOT NULL,
  tenant_id     UUID        REFERENCES public.tenants(id) ON DELETE CASCADE,
  record_id     TEXT,
  error_message TEXT        NOT NULL,
  attempted_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_audit_failures_table_attempted
  ON public.audit_failures (table_name, attempted_at DESC);

ALTER TABLE public.audit_failures ENABLE ROW LEVEL SECURITY;

-- Platform admins only (mirrors audit_logs SELECT in 012). No write
-- policies: only the SECURITY DEFINER trigger inserts (RLS bypass).
DROP POLICY IF EXISTS "platform admins read audit failures" ON public.audit_failures;
CREATE POLICY "platform admins read audit failures"
  ON public.audit_failures FOR SELECT
  USING (public.is_platform_admin());


-- ── (a2) audit_all_writes(): surface failures durably ───────────
CREATE OR REPLACE FUNCTION public.audit_all_writes()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_tenant  UUID;
  v_rec_id  TEXT;
  v_new     JSONB;
  v_old     JSONB;
  v_new_txt TEXT;
  v_old_txt TEXT;
BEGIN
  IF TG_OP = 'INSERT' THEN
    v_new := to_jsonb(NEW); v_old := NULL;
  ELSIF TG_OP = 'DELETE' THEN
    v_new := NULL;           v_old := to_jsonb(OLD);
  ELSE
    v_new := to_jsonb(NEW);  v_old := to_jsonb(OLD);
  END IF;

  -- 64KB cap per payload: truncate with a marker, never drop the row.
  IF v_new IS NOT NULL THEN
    v_new_txt := v_new::text;
    IF octet_length(v_new_txt) > 65536 THEN
      v_new := jsonb_build_object('_truncated', TRUE, '_bytes', octet_length(v_new_txt));
    END IF;
  END IF;
  IF v_old IS NOT NULL THEN
    v_old_txt := v_old::text;
    IF octet_length(v_old_txt) > 65536 THEN
      v_old := jsonb_build_object('_truncated', TRUE, '_bytes', octet_length(v_old_txt));
    END IF;
  END IF;

  -- JSONB-safe: tables without these columns yield NULL, not an error.
  v_tenant := NULLIF(COALESCE(v_new, v_old) ->> 'tenant_id', '')::uuid;
  v_rec_id := COALESCE(v_new, v_old) ->> 'id';

  INSERT INTO public.audit_logs
    (tenant_id, user_id, action, entity, entity_id, old_data, new_data, metadata)
  VALUES
    (v_tenant, auth.uid(), lower(TG_OP), TG_TABLE_NAME, v_rec_id,
     v_old, v_new,
     jsonb_build_object('trigger', 'audit_all_writes'));

  RETURN COALESCE(NEW, OLD);
EXCEPTION WHEN OTHERS THEN
  -- REG-P3-024: never silent. Record the failure durably in
  -- audit_failures (own nested block: a failure of the failure-log
  -- must still not block the observed write), then keep the 043
  -- WARNING for the server log. The write itself always proceeds.
  BEGIN
    INSERT INTO public.audit_failures
      (table_name, operation, tenant_id, record_id, error_message)
    VALUES
      (TG_TABLE_NAME, TG_OP, v_tenant, v_rec_id,
       left(COALESCE(SQLERRM, 'unknown error'), 1000));
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'audit_all_writes failure-log insert failed for %.% (%): %',
      TG_TABLE_SCHEMA, TG_TABLE_NAME, TG_OP, SQLERRM;
  END;
  RAISE WARNING 'audit_all_writes failed for %.% (%): % (see audit_failures)',
    TG_TABLE_SCHEMA, TG_TABLE_NAME, TG_OP, SQLERRM;
  RETURN COALESCE(NEW, OLD);
END;
$$;


-- ── (b) extended trigger coverage ────────────────────────────────
-- Original 5 (043) + every write-sensitive table. Tables absent on a
-- given database are skipped; re-running is a no-op (DROP IF EXISTS
-- first). audit_logs / audit_failures / schema_migrations /
-- edge_rate_limits / sync_applied_ops are deliberately excluded
-- (see header).
DO $$
DECLARE
  t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    -- 043 originals (sync-engine tables)
    'students', 'staff', 'attendance', 'results', 'classes',
    -- finance
    'fees', 'fee_items', 'fee_structures', 'invoices', 'invoice_items',
    'payments', 'payment_allocations', 'expenses', 'income',
    'transactions', 'refunds', 'discounts', 'scholarships',
    'receipt_sequences', 'accounts',
    -- access control
    'user_accounts', 'tenant_memberships', 'tenant_roles',
    'tenant_role_permissions', 'roles', 'role_permissions',
    'permissions', 'user_permissions', 'permission_delegations',
    'permission_scopes', 'app_roles',
    -- platform
    'tenants', 'tenant_settings', 'tenant_modules', 'licenses',
    'tenant_subscriptions', 'license_plans', 'platform_config',
    'platform_admins', 'super_admins', 'modules_catalog',
    -- notifications
    'notifications', 'notification_preferences',
    'notification_device_tokens',
    -- academic support + devices
    'student_guardians', 'teacher_class_assignments',
    'student_roll_sequences', 'devices', 'device_sessions'
  ] LOOP
    IF EXISTS (
      SELECT 1 FROM information_schema.tables
       WHERE table_schema = 'public' AND table_name = t
    ) THEN
      EXECUTE format('DROP TRIGGER IF EXISTS audit_writes ON public.%I', t);
      EXECUTE format(
        'CREATE TRIGGER audit_writes '
        'AFTER INSERT OR UPDATE OR DELETE ON public.%I '
        'FOR EACH ROW EXECUTE FUNCTION public.audit_all_writes()', t);
    END IF;
  END LOOP;
END $$;


-- ── ledger ───────────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version) VALUES ('062_audit_trigger_failures')
ON CONFLICT DO NOTHING;
