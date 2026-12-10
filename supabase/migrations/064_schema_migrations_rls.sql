-- ═══════════════════════════════════════════════════════════════
-- Madrasa-360 SaaS — Migration 064: RLS on schema_migrations
-- (REG-P4-015 / B-DB-009, F9)
--
-- PROBLEM: public.schema_migrations (the version ledger created in
-- 001) never had RLS. On a live database any authenticated client
-- could SELECT the full applied-migration list (a precise fingerprint
-- of the schema version and of which hardening migrations have or
-- have not landed) — and, with no policies at all, RLS was not even
-- enabled, so the table was readable by any role that could reach
-- it. Live readability was UNVERIFIED (no anon key at audit time);
-- this migration closes the hole in code regardless of the live
-- state, which the coordinator must still verify on the live
-- database (pending-user live check, REG-P4-015).
--
-- DECISION — enable RLS with a platform-admin-only SELECT policy,
-- and NO write policies (default-deny for clients):
--   * Safe because nothing in the app reads this table from the
--     client: grep over lib/, test/ and supabase/functions/ finds
--     no reference to schema_migrations — only docs and the staging
--     psql check (docs/DATABASE.md §50). The ledger is read by
--     operators, not by the app.
--   * The ledger-stamp pattern is unaffected: every migration ends
--     with INSERT INTO public.schema_migrations ... ON CONFLICT DO
--     NOTHING, and migrations run as the database owner (postgres /
--     Supabase CLI), which bypasses RLS. Only client-role writes
--     are denied — which is the point: an authenticated client must
--     never be able to forge an "applied" stamp for a migration
--     that never ran.
--   * Caveat for operators: the staging check
--     `psql "$STAGING_DB_URL" -c "SELECT version FROM
--     public.schema_migrations ..."` (docs/DATABASE.md) must run
--     as postgres/superuser (bypasses RLS) or as a user whose
--     auth.uid() has a platform_admins row. If it runs as a lesser
--     role it will now return zero rows instead of the ledger —
--     that is the intended closed behaviour, not a bug.
--
-- Idempotent: ALTER TABLE ... ENABLE ROW LEVEL SECURITY (no-op on
-- re-run) / DROP POLICY IF EXISTS / CREATE POLICY. Safe to re-run.
-- ═══════════════════════════════════════════════════════════════


ALTER TABLE public.schema_migrations ENABLE ROW LEVEL SECURITY;

-- Platform admins may read the ledger (operator visibility).
DROP POLICY IF EXISTS "platform admins read schema migrations" ON public.schema_migrations;
CREATE POLICY "platform admins read schema migrations"
  ON public.schema_migrations FOR SELECT
  USING (public.is_platform_admin());

-- No INSERT / UPDATE / DELETE policies: client writes are denied by
-- default. Ledger rows are written only by migrations running as the
-- database owner, which bypasses RLS.


-- ── ledger ───────────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version) VALUES ('064_schema_migrations_rls')
ON CONFLICT DO NOTHING;
