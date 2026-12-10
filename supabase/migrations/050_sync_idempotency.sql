-- ─────────────────────────────────────────────────────────────
-- 050_sync_idempotency.sql — wire-level idempotency for sync_apply
--
-- Problem (offline-first audit §10/d5): the client's sync queue has an
-- `operation_id` UUID per op, but `_callSyncApply` never sent it to the
-- server. A transport timeout AFTER the server applied the op → client
-- retry → the op was applied TWICE (double payment, duplicate row).
--
-- Fix:
--   1. `sync_applied_ops` records every applied (tenant_id, operation_id).
--   2. `sync_apply_idempotent()` wraps `sync_apply()`: if the operation_id
--      was already applied, it returns the stored result with
--      `already_applied: true` INSTEAD of re-applying.
--   3. The client (SyncEngine._callSyncApply) now sends `p_operation_id`
--      and calls `sync_apply_idempotent` instead of `sync_apply`.
--
-- RLS: service-role bypasses; authenticated users can only read/insert
-- rows for tenants they are members of (via is_tenant_member).
-- ─────────────────────────────────────────────────────────────

-- ── 1) dedupe table ──────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.sync_applied_ops (
  operation_id TEXT PRIMARY KEY,
  tenant_id    UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  entity       TEXT NOT NULL,
  entity_id    UUID,
  applied_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  result       JSONB NOT NULL DEFAULT '{}'::jsonb
);

CREATE INDEX IF NOT EXISTS ix_sync_applied_ops_tenant
  ON public.sync_applied_ops (tenant_id, applied_at DESC);

ALTER TABLE public.sync_applied_ops ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS sync_applied_ops_select ON public.sync_applied_ops;
CREATE POLICY sync_applied_ops_select ON public.sync_applied_ops
  FOR SELECT TO authenticated
  USING (public.is_tenant_member(tenant_id));

DROP POLICY IF EXISTS sync_applied_ops_insert ON public.sync_applied_ops;
CREATE POLICY sync_applied_ops_insert ON public.sync_applied_ops
  FOR INSERT TO authenticated
  WITH CHECK (public.is_tenant_member(tenant_id));

-- 2026-10-30: Supabase no longer auto-grants table privileges on NEW
-- public tables (existing projects). Without these, the Data API
-- returns "permission denied" for authenticated reads/inserts even
-- though the RLS policies above allow them. Grants mirror the
-- policies exactly: SELECT + INSERT only, authenticated only.
GRANT SELECT, INSERT ON public.sync_applied_ops TO authenticated;

-- Service role (used by the wrapper, SECURITY DEFINER) bypasses RLS.

-- ── 2) idempotent wrapper ─────────────────────────────────────
-- Same params as sync_apply plus p_operation_id (nullable for backward
-- compat with old clients that don't send it — they just get no dedupe).
CREATE OR REPLACE FUNCTION public.sync_apply_idempotent(
  p_entity        TEXT,
  p_entity_id     UUID,
  p_base_revision INT,
  p_payload       JSONB,
  p_op            TEXT,
  p_operation_id  TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_existing JSONB;
  v_result   JSONB;
  v_tenant   UUID;
BEGIN
  -- Fast path: no operation id → straight through (old clients).
  IF p_operation_id IS NULL OR p_operation_id = '' THEN
    RETURN public.sync_apply(
      p_entity, p_entity_id, p_base_revision, p_payload, p_op);
  END IF;

  -- Dedupe check: was this exact op already applied?
  SELECT result INTO v_existing
    FROM public.sync_applied_ops
   WHERE operation_id = p_operation_id;

  IF v_existing IS NOT NULL THEN
    -- Already applied: return the stored result, marked, WITHOUT
    -- re-applying. The client treats this as success.
    RETURN v_existing || jsonb_build_object('already_applied', true);
  END IF;

  -- Not seen before: apply for real.
  v_result := public.sync_apply(
    p_entity, p_entity_id, p_base_revision, p_payload, p_op);

  -- Record the application (only for definitive outcomes — transport
  -- failures never reach here; conflicts are recorded too so a retried
  -- conflicted op returns the same conflict instead of double-applying
  -- after the user resolves it elsewhere).
  v_tenant := NULLIF(p_payload->>'tenant_id', '')::UUID;
  BEGIN
    INSERT INTO public.sync_applied_ops
      (operation_id, tenant_id, entity, entity_id, result)
    VALUES
      (p_operation_id, v_tenant, p_entity, p_entity_id, v_result)
    ON CONFLICT (operation_id) DO NOTHING;
  EXCEPTION WHEN OTHERS THEN
    -- Dedupe bookkeeping must never fail the sync itself.
    NULL;
  END;

  RETURN v_result;
END;
$$;

-- ── 3) hygiene: applied-ops rows are small; keep 90 days ──────
-- (Runs with the existing maintenance; no cron required for correctness.)
CREATE OR REPLACE FUNCTION public.sync_applied_ops_hygiene()
RETURNS INT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_n INT;
BEGIN
  DELETE FROM public.sync_applied_ops
   WHERE applied_at < now() - INTERVAL '90 days';
  GET DIAGNOSTICS v_n = ROW_COUNT;
  RETURN v_n;
END;
$$;
