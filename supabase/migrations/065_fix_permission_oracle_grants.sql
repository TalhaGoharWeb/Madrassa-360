-- ═══════════════════════════════════════════════════════════════
-- Madrasa-360 SaaS — Migration 065: restore tenant_has_permission grant
-- (REG-P1-009 follow-up to 031 / SEC-M6)
--
-- PROBLEM: 031 (SEC-M6) revoked EXECUTE on the three permission
-- helpers from authenticated/anon, assuming "RLS policies keep
-- working: they run these functions as SECURITY DEFINER regardless
-- of the caller's grant". That assumption is wrong in PostgreSQL:
-- calling even a SECURITY DEFINER function requires EXECUTE.
-- 115 RLS policies call tenant_has_permission(); with the grant
-- gone, EVERY non-platform-admin query against a protected table
-- fails with 42501. Verified live 11 Dec 2026 with a real
-- tenant_owner account (read-only test): SELECT on students ->
-- HTTP 400, "permission denied for function tenant_has_permission".
-- Only platform admins kept working (is_platform_admin() short-
-- circuits the OR in every policy), which is why the breakage went
-- unnoticed since 031 applied (4 Oct 2026).
--
-- DECISION — re-grant EXECUTE on tenant_has_permission ONLY:
--   * The function is auth.uid()-bound internally (049): every
--     user reference inside is auth.uid(), so a caller can only
--     probe their OWN permissions in a tenant. Re-granting it
--     opens no oracle; tenant existence is not leaked either
--     (FALSE for tenants you are not in and for tenants that do
--     not exist alike).
--   * user_effective_permission(UUID,UUID,TEXT) and
--     user_code_denied(UUID,UUID,TEXT) stay revoked: they take an
--     arbitrary p_user_id, so granting them would reopen the
--     SEC-M6 oracle. No RLS policy calls them directly (verified
--     live 11 Dec 2026: 0 policies); nested calls from SECURITY
--     DEFINER functions and triggers run as postgres and are
--     unaffected by the revoke. test/db/04 check (6) enforces the
--     revoke; check (7) added there enforces this grant.
--   * Grant is to `authenticated` only (matching 020's original
--     grant); anon never reaches the oracle in a policy
--     (is_tenant_member is false for anon, so the AND
--     short-circuits first).
--
-- Idempotent: GRANT ... is a safe no-op when already granted.
-- ═══════════════════════════════════════════════════════════════

GRANT EXECUTE ON FUNCTION public.tenant_has_permission(UUID, TEXT) TO authenticated;


-- ── ledger ───────────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version) VALUES ('065_fix_permission_oracle_grants')
ON CONFLICT DO NOTHING;
