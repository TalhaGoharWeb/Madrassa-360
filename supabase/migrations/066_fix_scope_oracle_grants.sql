-- ═══════════════════════════════════════════════════════════════
-- Madrasa-360 SaaS — Migration 066: restore scope_allows +
-- result_class_id grants revoked by 049 (REG-P1-009 follow-up)
--
-- PROBLEM: 049 section (D) ("Revoke residual parameterized
-- oracles (031 follow-up)") revoked EXECUTE on scope_allows,
-- user_is_tenant_admin and result_class_id, repeating 031's wrong
-- assumption ("RLS policies keep working (SECURITY DEFINER)").
-- In PostgreSQL, calling even a SECURITY DEFINER function requires
-- EXECUTE. 6 RLS policies call scope_allows() directly
-- (attendance insert/update/delete, results insert/update/delete)
-- and 3 results policies also call result_class_id(), so every
-- non-platform-admin attendance/results write fails with 42501.
-- Verified on staging (re-run #4, S7) and on live 11 Dec 2026
-- (grants + pg_policies). Same outage class as 031, second
-- instance; the full-chain sweep finds no further REVOKE EXECUTE
-- ON FUNCTION in migrations 001–065, so this closes the class.
--
-- DECISION:
--   * scope_allows: redefined below as 022's fail-closed body
--     VERBATIM, plus a self-binding guard at the top. Every policy
--     passes auth.uid() as p_user_id, so the guard changes no
--     policy outcome; a direct caller passing someone else's id
--     gets FALSE instead of a probe result (SEC-M6 stays closed).
--     Platform admins and service_role keep the parameterized
--     form. No internal caller passes a non-self id (verified by
--     grep over migrations, functions, lib/, test/ 11 Dec 2026),
--     so the guard breaks nothing. 022's own comment confirms the
--     grant was meant to stay ("scope_allows() keeps its 020
--     grant (authenticated may execute)").
--   * result_class_id: plain re-grant. It resolves a class from
--     (exam_id, student_id) — pure data lookup, no user_id, no
--     permission code; a caller learns nothing they could not
--     read from exams/students directly.
--   * user_is_tenant_admin stays revoked: 0 policies call it
--     (verified live); its only callers are SECURITY DEFINER
--     nested calls (019 delegation trigger, 020 is_tenant_admin
--     wrapper), which run as postgres and are unaffected.
--   * Grants are to `authenticated` only (matching 020/022);
--     anon never reaches these helpers in a policy.
--   * test/db/04 gains check (8) guarding both grants.
--
-- Idempotent: CREATE OR REPLACE + GRANT are safe no-ops on re-run.
-- ═══════════════════════════════════════════════════════════════

-- ── (a) scope_allows: 022 fail-closed body + self-binding guard ──
CREATE OR REPLACE FUNCTION public.scope_allows(
  p_tenant_id UUID,
  p_user_id   UUID,
  p_code      TEXT,
  p_class_id  UUID DEFAULT NULL
)
RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_scope   TEXT;
  v_ref     JSONB;
  v_starts  TIMESTAMPTZ;
  v_expires TIMESTAMPTZ;
  v_rows    BIGINT;
BEGIN
  -- 066: self-binding guard (SEC-M6). Policies always pass auth.uid()
  -- as p_user_id; a direct caller passing someone else's id could
  -- otherwise probe that user's scope coverage. Platform admins and
  -- the service_role keep the parameterized form; everyone else
  -- asking about another user gets FALSE.
  IF p_user_id IS DISTINCT FROM auth.uid()
     AND NOT public.is_platform_admin()
     AND auth.role() IS DISTINCT FROM 'service_role' THEN
    RETURN FALSE;
  END IF;

  SELECT ps.scope_type, ps.scope_ref, ps.starts_at, ps.expires_at
    INTO v_scope, v_ref, v_starts, v_expires
    FROM public.permission_scopes ps
    JOIN public.permissions p ON p.id = ps.permission_id
   WHERE ps.tenant_id = p_tenant_id
     AND ps.user_id   = p_user_id
     AND p.code       = p_code
   LIMIT 1;
  GET DIAGNOSTICS v_rows = ROW_COUNT;

  IF v_rows = 0 THEN
    RETURN FALSE;  -- 022: no scope row → fail closed (was: fail open)
  END IF;
  IF v_starts IS NOT NULL AND v_starts > now() THEN
    RETURN FALSE;  -- scope window has not started yet
  END IF;
  IF v_expires IS NOT NULL AND v_expires <= now() THEN
    RETURN FALSE;  -- scope window has expired
  END IF;
  IF v_scope = 'all' THEN
    RETURN TRUE;
  END IF;
  IF p_class_id IS NULL THEN
    RETURN FALSE;  -- narrower scope, unverifiable target: fail closed
  END IF;

  IF v_scope = 'classes' THEN
    -- class_ids stored as JSONB text array; compare as text to avoid
    -- uuid-cast failures on malformed entries
    RETURN p_class_id::TEXT = ANY (
             ARRAY(SELECT jsonb_array_elements_text(v_ref -> 'class_ids'))
           );
  ELSIF v_scope = 'students' THEN
    -- allow when at least one of the scoped students is enrolled in
    -- the target class
    RETURN EXISTS (
      SELECT 1
        FROM public.students s
       WHERE s.tenant_id = p_tenant_id
         AND s.class_id  = p_class_id
         AND s.id::TEXT = ANY (
               ARRAY(SELECT jsonb_array_elements_text(v_ref -> 'student_ids'))
             )
    );
  ELSIF v_scope = 'department' THEN
    -- The data model has no department dimension on classes/darjas/
    -- students (department exists only on staff), so a department
    -- scope cannot be evaluated against a class target: fail closed.
    RETURN FALSE;
  ELSE
    RETURN FALSE;  -- unknown scope_type: fail closed
  END IF;
END;
$$;


-- ── (b) restore the grants 049 revoked ───────────────────────────
GRANT EXECUTE ON FUNCTION public.scope_allows(UUID, UUID, TEXT, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.result_class_id(UUID, UUID) TO authenticated;


-- ── ledger ───────────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version) VALUES ('066_fix_scope_oracle_grants')
ON CONFLICT DO NOTHING;
