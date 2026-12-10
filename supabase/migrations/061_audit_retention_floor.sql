-- ═══════════════════════════════════════════════════════════════
-- Madrasa-360 SaaS — Migration 061: audit_retention() minimum floor
-- (REG-P3-023 / B-DB-006)
--
-- PROBLEM: 044's audit_retention() validated p_batch but placed no
-- lower bound on p_retention — a platform admin (or a compromised /
-- misconfigured scheduled job calling with the service_role key)
-- could pass INTERVAL '0' and delete the ENTIRE audit history in
-- one call. Audit history is the tamper-evidence trail for every
-- privileged operation (role grants, invoice voids, suspensions);
-- silently wiping it must not be one bad parameter away.
--
-- FIX: a minimum retention floor of 90 days (one academic term).
--   * p_retention < 90 days is rejected with an exception; the
--     documented 13-month default is untouched.
--   * 90 days (not 13 months) is deliberate: operators must stay
--     able to shorten retention deliberately (e.g. storage pressure
--     on a small deployment), but never below one full term of
--     history, and never to zero. A floor equal to the default would
--     make the parameter meaningless; a floor of zero would make the
--     check meaningless.
--   * The floor is enforced inside the function (CREATE OR REPLACE),
--     so it binds every caller — RPC, scheduled job, or SQL — not
--     just the documented job.
--   * A negative retention (which would delete rows NEWER than
--     now() - p_retention, i.e. nearly everything) is rejected by
--     the same check.
--
-- The floor value is also recorded in the function's COMMENT so an
-- operator reading the catalog sees the bound without this file.
--
-- Idempotent: CREATE OR REPLACE / COMMENT. Safe to re-run.
-- ═══════════════════════════════════════════════════════════════


CREATE OR REPLACE FUNCTION public.audit_retention(
  p_retention INTERVAL DEFAULT make_interval(months => 13),
  p_batch     INT      DEFAULT 10000
)
RETURNS BIGINT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_total BIGINT := 0;
  v_n     BIGINT;
BEGIN
  -- Platform admins only; service_role allowed for the scheduled job.
  IF NOT (public.is_platform_admin()
          OR COALESCE(auth.jwt()->>'role', '') = 'service_role') THEN
    RAISE EXCEPTION 'audit_retention: platform admin only';
  END IF;

  IF p_batch < 1 OR p_batch > 100000 THEN
    RAISE EXCEPTION 'audit_retention: p_batch must be between 1 and 100000';
  END IF;

  -- REG-P3-023 floor: retention below 90 days would destroy the
  -- tamper-evidence trail (INTERVAL '0' wipes all history). The
  -- 13-month default is unchanged; operators may shorten it, but
  -- never below one academic term.
  IF p_retention < INTERVAL '90 days' THEN
    RAISE EXCEPTION 'audit_retention: p_retention must be at least 90 days (got %) — audit history cannot be wiped below one academic term', p_retention;
  END IF;

  LOOP
    DELETE FROM public.audit_logs a
     WHERE a.id IN (
       SELECT id FROM public.audit_logs
        WHERE created_at < now() - p_retention
        ORDER BY created_at
        LIMIT p_batch
     );
    GET DIAGNOSTICS v_n = ROW_COUNT;
    v_total := v_total + v_n;
    EXIT WHEN v_n < p_batch;
  END LOOP;

  RETURN v_total;
END;
$$;

REVOKE ALL ON FUNCTION public.audit_retention(INTERVAL, INT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.audit_retention(INTERVAL, INT) TO authenticated;

COMMENT ON FUNCTION public.audit_retention(INTERVAL, INT) IS
  'Deletes audit_logs older than p_retention (default 13 months) in batches. '
  'Platform-admin-only RPC; schedule monthly via pg_cron or an Edge Function. '
  'Add an archive export before enabling if long-term archives are required. '
  'REG-P3-023: p_retention has a 90-day minimum floor — shorter retentions are rejected.';


-- ── ledger ───────────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version) VALUES ('061_audit_retention_floor')
ON CONFLICT DO NOTHING;
