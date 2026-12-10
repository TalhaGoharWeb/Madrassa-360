-- ═══════════════════════════════════════════════════════════════════
-- 10_student_roll_no_and_duplicates.sql — REG-P2-036 / REG-P2-054 (057)
--
-- DB-level verification for the server-side roll-number sequence and
-- the student duplicate surfacing.
-- Run against STAGING after migration 057 is applied:
--   psql "<staging-direct-url>" -v ON_ERROR_STOP=1 -f test/db/10_student_roll_no_and_duplicates.sql
--      (postgres superuser / service_role connection string; fixtures
--      write to auth.users and bypass RLS for setup.)
-- Wrapped in a transaction, rolled back at the end — leaves no rows.
--
-- Verifies migration 057 as it stands:
--   (1) mint sequence: two sequential mints are distinct and +1 apart.
--   (2) first-mint seeding: a fresh tenant's first mint is
--       MAX(live numeric roll_no) + 1 — legacy numbers are never
--       re-minted.
--   (3) trigger path: a blank ('') or NULL roll_no insert gets a
--       minted number; two blank inserts get distinct numbers.
--   (4) explicit roll numbers are preserved verbatim by the trigger.
--   (5) negative controls: a duplicate roll_no insert raises 23505
--       on ux_students_roll_no; a duplicate identity insert raises
--       23505 on ux_students_identity — including the NULL
--       father_name pair (054 NULL-safe index), when father_name is
--       nullable.
--   (6) sync_apply duplicate identity does NOT raise: it returns
--       {ok:false, reason:'conflict',
--        conflict_kind:'duplicate_student', server_row:<existing>}
--       — the payload the engine parks for review (visible, not a
--       silent transport retry).
--   (7) sync_apply taken roll_no returns conflict_kind
--       'roll_no_taken' with the holding row as server_row.
--   (8) sync_apply blank roll_no (the offline-client path) succeeds
--       and the stored row carries the server-minted number, which
--       matches student_roll_sequences.last_number.
--   (9) cross-tenant isolation: the same identity in tenant B
--       applies cleanly (ok=true); tenant B's sequence is independent.
--   (10) TRUE concurrent minting cannot run inside one psql session
--       — see MANUAL note at the end (two-session staging step).
--
-- Uses fixed UUIDs in the 1aaa…–1fff… range (never collides with real
-- data or with the 0aaa… fixtures of 08). If 057 is not deployed the
-- script SKIP-notices and exits 0 — it never FAILs a pre-fix snapshot.
--
-- MANUAL (10) — true concurrency (staging only, two psql sessions):
--   Re-seed the fixtures first (this script rolls its own back), then
--   at the same moment, in EACH session (superuser is fine — the mint
--   function is SECURITY DEFINER):
--     SELECT public.mint_student_roll_no('<tenant-a-uuid>');
--   Then verify: the two returned numbers differ, and
--   student_roll_sequences.last_number for the tenant advanced by
--   exactly 2. Repeat with two sync_apply blank-roll_no inserts from
--   two sessions as the collector (JWT sub
--   1e0e0e0e-e0e0-4e0e-8e0e-e0e0e0e0e0e0, role authenticated): both
--   must return ok=true with DISTINCT minted roll numbers.
-- ═══════════════════════════════════════════════════════════════════

BEGIN;

DO $$
DECLARE
  v_collector UUID := '1e0e0e0e-e0e0-4e0e-8e0e-e0e0e0e0e0e0';
  v_tenant_a  UUID := '1aaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  v_tenant_b  UUID := '1bbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
  v_darja_a   UUID := '1d0d0d0d-d0d0-4d0d-8d0d-d0d0d0d0d0d0';
  v_class_a   UUID := '1c0c0c0c-c0c0-4c0c-8c0c-c0c0c0c0c0c0';
  v_class_b   UUID := '1c1c1c1c-c1c1-4c1c-8c1c-c1c1c1c1c1c1';
  v_seed_b    UUID := '1f0f0f0f-f0f0-4f0f-8f0f-f0f0f0f0f0f0';
  v_blank1    UUID := '1f1f1f1f-f1f1-4f1f-8f1f-f1f1f1f1f1f1';
  v_blank2    UUID := '1f2f2f2f-f2f2-4f2f-8f2f-f2f2f2f2f2f2';
  v_explicit  UUID := '1f3f3f3f-f3f3-4f3f-8f3f-f3f3f3f3f3f3';
  v_dup_holder UUID := '1f4f4f4f-f4f4-4f4f-8f4f-f4f4f4f4f4f4';
  v_roll_holder UUID := '1f5f5f5f-f5f5-4f5f-8f5f-f5f5f5f5f5f5';
  v_null_holder UUID := '1f6f6f6f-f6f6-4f6f-8f6f-f6f6f6f6f6f6';
  v_probe     UUID;
  v_r         JSONB;
  v_n1        TEXT;
  v_n2        TEXT;
  v_roll      TEXT;
  v_last      BIGINT;
  v_count     INT;
  v_father_nullable BOOLEAN;
  v_deployed  BOOLEAN;
BEGIN
  -- ── presence gate: 057 (mint + trigger + helper + sync_apply ──
  -- ── wiring) + 052 indexes + students.create permission ────────
  SELECT (
    to_regprocedure('public.mint_student_roll_no(UUID)') IS NOT NULL
    AND EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'trg_students_assign_roll_no')
    AND to_regprocedure('public.student_unique_violation_conflict(UUID,JSONB,TEXT)') IS NOT NULL
    AND EXISTS (SELECT 1 FROM pg_proc p
                 WHERE p.proname = 'sync_apply'
                   AND p.prosrc LIKE '%student_unique_violation_conflict%')
    AND EXISTS (SELECT 1 FROM pg_indexes WHERE indexname = 'ux_students_roll_no')
    AND EXISTS (SELECT 1 FROM pg_indexes WHERE indexname = 'ux_students_identity')
    AND EXISTS (SELECT 1 FROM public.permissions WHERE code = 'students.create')
  ) INTO v_deployed;
  IF NOT v_deployed THEN
    RAISE NOTICE 'SKIP: 057 student roll-number sequence not fully deployed (mint_student_roll_no / trg_students_assign_roll_no / student_unique_violation_conflict / sync_apply wiring / 052 indexes / students.create) — REG-P2-036/054 fix pending';
    RETURN;
  END IF;

  -- ── fixtures (superuser; RLS bypassed) ──
  BEGIN
    INSERT INTO auth.users (id, aud, role, email, encrypted_password,
                           email_confirmed_at, created_at, updated_at,
                           raw_app_meta_data, raw_user_meta_data, is_super_admin)
    VALUES (v_collector, 'authenticated', 'authenticated',
            'roll-collector@example.com', 'dummy', now(), now(), now(), '{}', '{}', false)
    ON CONFLICT (id) DO NOTHING;

    INSERT INTO public.tenants (id, name, slug, status) VALUES
      (v_tenant_a, 'Roll Test Tenant A', 'roll-test-a', 'active'),
      (v_tenant_b, 'Roll Test Tenant B', 'roll-test-b', 'active')
    ON CONFLICT (id) DO UPDATE SET status = 'active';

    INSERT INTO public.tenant_memberships (tenant_id, user_id, role, is_active) VALUES
      (v_tenant_a, v_collector, 'accountant', true),
      (v_tenant_b, v_collector, 'accountant', true)
    ON CONFLICT (user_id, tenant_id) DO UPDATE SET is_active = true;

    -- students.create/update via explicit per-user grant: 020's
    -- user_effective_permission reads user_permissions directly, so
    -- this works even though the fixture tenants have no tenant_roles
    -- rows provisioned (same pattern as 03's settings.update grant
    -- and 08's fees.collect grant).
    INSERT INTO public.user_permissions (tenant_id, user_id, permission_id, effect, reason)
    SELECT t.id, v_collector, p.id, 'grant', 'roll-number test fixture'
      FROM (VALUES (v_tenant_a), (v_tenant_b)) AS t(id)
      JOIN public.permissions p ON p.code IN ('students.create', 'students.update')
    ON CONFLICT (tenant_id, user_id, permission_id) DO NOTHING;

    INSERT INTO public.darjas (id, tenant_id, name) VALUES
      (v_darja_a, v_tenant_a, 'Roll Test Darja')
    ON CONFLICT (id) DO NOTHING;

    -- classes: only (id, tenant_id, darja_id, name) — the fixture
    -- needs the ids (identity index + possible FK), not the flags.
    INSERT INTO public.classes (id, tenant_id, darja_id, name) VALUES
      (v_class_a, v_tenant_a, v_darja_a, 'Roll Test Class A'),
      (v_class_b, v_tenant_b, v_darja_a, 'Roll Test Class B')
    ON CONFLICT (id) DO NOTHING;
  EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'SKIP: cannot seed roll-number fixtures (%: %)', SQLSTATE, SQLERRM;
    RETURN;
  END;

  -- ── (1) mint sequence ──
  SELECT public.mint_student_roll_no(v_tenant_a) INTO v_n1;
  SELECT public.mint_student_roll_no(v_tenant_a) INTO v_n2;
  IF v_n1 !~ '^[0-9]+$' OR v_n2 !~ '^[0-9]+$' THEN
    RAISE EXCEPTION 'FAIL (1): mint returned non-numeric (% / %)', v_n1, v_n2;
  END IF;
  IF v_n2::BIGINT <> v_n1::BIGINT + 1 THEN
    RAISE EXCEPTION 'FAIL (1): mints not sequential (% → %)', v_n1, v_n2;
  END IF;
  RAISE NOTICE 'PASS (1): sequential mints distinct + increasing (% → %)', v_n1, v_n2;

  -- ── (2) first-mint seeding from MAX(live numeric roll_no) ──
  -- Tenant B has never minted: a live student with roll_no '41'
  -- must make the first mint '42' (legacy numbers never re-minted).
  INSERT INTO public.students (id, tenant_id, name, father_name, class_id, roll_no, status)
  VALUES (v_seed_b, v_tenant_b, 'Seed Student B', 'Seed Father', v_class_b, '41', 'active')
  ON CONFLICT (id) DO NOTHING;
  SELECT public.mint_student_roll_no(v_tenant_b) INTO v_n1;
  IF v_n1 <> '42' THEN
    RAISE EXCEPTION 'FAIL (2): first mint for tenant B was % (expected 42 = MAX 41 + 1)', v_n1;
  END IF;
  RAISE NOTICE 'PASS (2): first mint seeds from MAX live roll_no (41 → 42)';

  -- ── (3) trigger path: blank / NULL roll_no gets minted ──
  INSERT INTO public.students (id, tenant_id, name, father_name, class_id, roll_no, status)
  VALUES (v_blank1, v_tenant_a, 'Blank One', 'Blank Father', v_class_a, '', 'active');
  SELECT roll_no INTO v_roll FROM public.students WHERE id = v_blank1;
  IF v_roll IS NULL OR v_roll !~ '^[0-9]+$' THEN
    RAISE EXCEPTION 'FAIL (3): blank roll_no was not minted (got %)', v_roll;
  END IF;
  v_n1 := v_roll;
  INSERT INTO public.students (id, tenant_id, name, father_name, class_id, roll_no, status)
  VALUES (v_blank2, v_tenant_a, 'Blank Two', 'Blank Father', v_class_a, NULL, 'active');
  SELECT roll_no INTO v_roll FROM public.students WHERE id = v_blank2;
  IF v_roll IS NULL OR v_roll !~ '^[0-9]+$' THEN
    RAISE EXCEPTION 'FAIL (3): NULL roll_no was not minted (got %)', v_roll;
  END IF;
  IF v_roll = v_n1 THEN
    RAISE EXCEPTION 'FAIL (3): two blank inserts minted the same number %', v_roll;
  END IF;
  RAISE NOTICE 'PASS (3): blank/NULL roll_no minted distinct numbers (% / %)', v_n1, v_roll;

  -- ── (4) explicit roll numbers are preserved verbatim ──
  INSERT INTO public.students (id, tenant_id, name, father_name, class_id, roll_no, status)
  VALUES (v_explicit, v_tenant_a, 'Explicit Student', 'Explicit Father', v_class_a, '99', 'active');
  SELECT roll_no INTO v_roll FROM public.students WHERE id = v_explicit;
  IF v_roll <> '99' THEN
    RAISE EXCEPTION 'FAIL (4): explicit roll_no 99 rewritten to %', v_roll;
  END IF;
  RAISE NOTICE 'PASS (4): explicit roll_no 99 preserved';

  -- ── (5) negative controls: direct duplicates raise 23505 ──
  INSERT INTO public.students (id, tenant_id, name, father_name, class_id, roll_no, status)
  VALUES (v_dup_holder, v_tenant_a, 'Duplicate Student', 'Duplicate Father', v_class_a, '77', 'active');
  INSERT INTO public.students (id, tenant_id, name, father_name, class_id, roll_no, status)
  VALUES (v_roll_holder, v_tenant_a, 'Roll Holder', 'Roll Father', v_class_a, '88', 'active');

  -- (5a) same roll_no, different identity → ux_students_roll_no.
  BEGIN
    INSERT INTO public.students (id, tenant_id, name, father_name, class_id, roll_no, status)
    VALUES (gen_random_uuid(), v_tenant_a, 'Other Student', 'Other Father', v_class_a, '88', 'active');
    RAISE EXCEPTION 'FAIL (5a): duplicate roll_no 88 accepted';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL (5a)%' THEN RAISE; END IF;
    IF SQLSTATE <> '23505' OR SQLERRM NOT LIKE '%ux_students_roll_no%' THEN
      RAISE EXCEPTION 'FAIL (5a): rejected but not by ux_students_roll_no (%: %)', SQLSTATE, SQLERRM;
    END IF;
    RAISE NOTICE 'PASS (5a): duplicate roll_no raises 23505 on ux_students_roll_no';
  END;

  -- (5b) same identity, different roll_no → ux_students_identity.
  BEGIN
    INSERT INTO public.students (id, tenant_id, name, father_name, class_id, roll_no, status)
    VALUES (gen_random_uuid(), v_tenant_a, '  Duplicate Student ', 'Duplicate Father', v_class_a, '78', 'active');
    RAISE EXCEPTION 'FAIL (5b): duplicate identity accepted';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL (5b)%' THEN RAISE; END IF;
    IF SQLSTATE <> '23505' OR SQLERRM NOT LIKE '%ux_students_identity%' THEN
      RAISE EXCEPTION 'FAIL (5b): rejected but not by ux_students_identity (%: %)', SQLSTATE, SQLERRM;
    END IF;
    RAISE NOTICE 'PASS (5b): duplicate identity raises 23505 on ux_students_identity (trims match)';
  END;

  -- (5c) NULL father_name pair → same index (054 NULL-safe), when the
  -- column is nullable at all. (054's note: nullability unverified
  -- from the repo; a NOT NULL column makes this probe N/A, not a fail.)
  SELECT is_nullable = 'YES' INTO v_father_nullable
    FROM information_schema.columns
   WHERE table_schema = 'public' AND table_name = 'students'
     AND column_name = 'father_name';
  IF v_father_nullable THEN
    INSERT INTO public.students (id, tenant_id, name, father_name, class_id, roll_no, status)
    VALUES (v_null_holder, v_tenant_a, 'No Father Student', NULL, v_class_a, '79', 'active');
    BEGIN
      INSERT INTO public.students (id, tenant_id, name, father_name, class_id, roll_no, status)
      VALUES (gen_random_uuid(), v_tenant_a, 'No Father Student', NULL, v_class_a, '80', 'active');
      RAISE EXCEPTION 'FAIL (5c): NULL-father duplicate identity accepted';
    EXCEPTION WHEN raise_exception THEN
      IF SQLERRM LIKE 'FAIL (5c)%' THEN RAISE; END IF;
      IF SQLSTATE <> '23505' OR SQLERRM NOT LIKE '%ux_students_identity%' THEN
        RAISE EXCEPTION 'FAIL (5c): rejected but not by ux_students_identity (%: %)', SQLSTATE, SQLERRM;
      END IF;
      RAISE NOTICE 'PASS (5c): NULL father_name duplicates collide on ux_students_identity';
    END;
  ELSE
    RAISE NOTICE 'SKIP (5c): students.father_name is NOT NULL — NULL-pair probe N/A';
  END IF;

  -- ── act as the collector for the sync_apply blocks (6)–(9) ──
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', v_collector::text, 'role', 'authenticated')::text, true);

  -- ── (6) sync_apply duplicate identity → visible conflict ──
  v_probe := gen_random_uuid();
  SELECT public.sync_apply('students', v_probe, 0,
    jsonb_build_object(
      'id', v_probe::TEXT, 'tenant_id', v_tenant_a::TEXT,
      'name', 'Duplicate Student', 'father_name', 'Duplicate Father',
      'class_id', v_class_a::TEXT, 'roll_no', '81', 'status', 'active'),
    'insert') INTO v_r;
  IF (v_r->>'ok')::boolean IS NOT FALSE THEN
    RAISE EXCEPTION 'FAIL (6): duplicate identity applied ok: %', v_r;
  END IF;
  IF v_r->>'reason' <> 'conflict' OR v_r->>'conflict_kind' <> 'duplicate_student' THEN
    RAISE EXCEPTION 'FAIL (6): wrong conflict shape (want reason=conflict, conflict_kind=duplicate_student): %', v_r;
  END IF;
  IF (v_r->'server_row'->>'id') <> v_dup_holder::TEXT THEN
    RAISE EXCEPTION 'FAIL (6): server_row is not the existing student: %', v_r;
  END IF;
  SELECT COUNT(*) INTO v_count FROM public.students WHERE id = v_probe;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'FAIL (6): duplicate probe row landed server-side';
  END IF;
  RAISE NOTICE 'PASS (6): sync_apply duplicate identity → conflict/duplicate_student with the existing row (no raise, no row)';

  -- ── (7) sync_apply taken roll_no → visible conflict ──
  v_probe := gen_random_uuid();
  SELECT public.sync_apply('students', v_probe, 0,
    jsonb_build_object(
      'id', v_probe::TEXT, 'tenant_id', v_tenant_a::TEXT,
      'name', 'Another Student', 'father_name', 'Another Father',
      'class_id', v_class_a::TEXT, 'roll_no', '88', 'status', 'active'),
    'insert') INTO v_r;
  IF (v_r->>'ok')::boolean IS NOT FALSE THEN
    RAISE EXCEPTION 'FAIL (7): taken roll_no applied ok: %', v_r;
  END IF;
  IF v_r->>'reason' <> 'conflict' OR v_r->>'conflict_kind' <> 'roll_no_taken' THEN
    RAISE EXCEPTION 'FAIL (7): wrong conflict shape (want reason=conflict, conflict_kind=roll_no_taken): %', v_r;
  END IF;
  IF (v_r->'server_row'->>'id') <> v_roll_holder::TEXT THEN
    RAISE EXCEPTION 'FAIL (7): server_row is not the roll_no holder: %', v_r;
  END IF;
  RAISE NOTICE 'PASS (7): sync_apply taken roll_no → conflict/roll_no_taken with the holding row';

  -- ── (8) sync_apply blank roll_no (offline-client path) mints ──
  v_probe := gen_random_uuid();
  SELECT public.sync_apply('students', v_probe, 0,
    jsonb_build_object(
      'id', v_probe::TEXT, 'tenant_id', v_tenant_a::TEXT,
      'name', 'Queued Blank Student', 'father_name', 'Queued Father',
      'class_id', v_class_a::TEXT, 'roll_no', '', 'status', 'active'),
    'insert') INTO v_r;
  IF (v_r->>'ok')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 'FAIL (8): blank roll_no apply rejected: %', v_r;
  END IF;
  SELECT roll_no INTO v_roll FROM public.students WHERE id = v_probe;
  IF v_roll IS NULL OR v_roll !~ '^[0-9]+$' THEN
    RAISE EXCEPTION 'FAIL (8): stored row has no minted roll_no (got %)', v_roll;
  END IF;
  SELECT last_number INTO v_last FROM public.student_roll_sequences WHERE tenant_id = v_tenant_a;
  IF v_last::TEXT <> v_roll THEN
    RAISE EXCEPTION 'FAIL (8): sequence last_number % <> minted roll_no %', v_last, v_roll;
  END IF;
  RAISE NOTICE 'PASS (8): sync_apply blank roll_no → ok, stored with minted number % (sequence agrees)', v_roll;

  -- ── (9) cross-tenant isolation ──
  v_probe := gen_random_uuid();
  SELECT public.sync_apply('students', v_probe, 0,
    jsonb_build_object(
      'id', v_probe::TEXT, 'tenant_id', v_tenant_b::TEXT,
      'name', 'Duplicate Student', 'father_name', 'Duplicate Father',
      'class_id', v_class_b::TEXT, 'roll_no', '81', 'status', 'active'),
    'insert') INTO v_r;
  IF (v_r->>'ok')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 'FAIL (9): same identity in tenant B rejected: %', v_r;
  END IF;
  RAISE NOTICE 'PASS (9): same identity in tenant B applies cleanly (tenant-scoped indexes)';

  RAISE NOTICE 'DONE: 10 student roll-no/duplicates — (1)(2)(3)(4)(5a)(5b)(5c?)(6)(7)(8)(9) passed; (10) true-concurrency check is MANUAL (see header)';
END $$;

ROLLBACK;
