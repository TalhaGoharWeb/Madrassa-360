-- ═══════════════════════════════════════════════════════════════════
-- 12_exam_publish_guards.sql — REG-P2-023 + REG-P2-030 + REG-P2-005 (server parts)
--
-- Asserts the 058 fix for exam publish state + grade bands + marks:
--   (a) exams.status CHECK exists; a bogus status is rejected.
--   (b) happy path: draft→published and published→locked succeed for
--       a results.publish holder; the stored status actually changes.
--   (c) illegal transitions raise: published→draft, locked→anything,
--       draft→locked, and INSERT with a non-draft status.
--   (d) publish permission: a member with exams.update but WITHOUT
--       results.publish cannot move the status (trigger, not just RLS).
--   (e) marks CHECK (042, strengthened by 058): marks > total,
--       negative marks, NULL marks_obtained, NULL total_marks all
--       raise; a valid row inserts.
--   (f) grade_bands shape CHECK: malformed values are rejected, a
--       valid custom scale and NULL are accepted.
--   (g) publish-aware results RLS: before any publish, a results.view
--       holder and a parent see NO rows while a marker (results.enter)
--       sees the drafts; after publish/lock, the viewer and the parent
--       see the published/locked rows but still not the draft ones.
--   (h) locked-exam results guard: INSERT / UPDATE / soft-delete /
--       DELETE on a locked exam's results all raise; the same writes
--       on a merely published exam still succeed (corrections until lock).
--
-- Sections (e), (g), (h) need results rows; they are skipped with a
-- NOTICE (not a failure) if the legacy results table lacks any needed
-- column — the legacy table has no CREATE TABLE in the repo, so its
-- exact shape is verified here rather than assumed. The exams and
-- grade_bands sections always run.
--
-- RUN: psql "<staging-direct-url>" -v ON_ERROR_STOP=1 -f test/db/12_exam_publish_guards.sql
--      Wrapped in a transaction, rolled back at the end.
-- ═══════════════════════════════════════════════════════════════════

BEGIN;

-- ── fixtures (as superuser; RLS bypassed) ──────────────────────────
INSERT INTO auth.users (id, aud, role, email, encrypted_password,
                       email_confirmed_at, created_at, updated_at,
                       raw_app_meta_data, raw_user_meta_data, is_super_admin)
VALUES
  ('a2010101-0101-4101-8101-a20101010101', 'authenticated', 'authenticated',
   'pub-publisher@example.com', 'dummy', now(), now(), now(), '{}', '{}', false),
  ('a2020202-0202-4202-8202-a20202020202', 'authenticated', 'authenticated',
   'pub-marker@example.com', 'dummy', now(), now(), now(), '{}', '{}', false),
  ('a2030303-0303-4303-8303-a20303030303', 'authenticated', 'authenticated',
   'pub-viewer@example.com', 'dummy', now(), now(), now(), '{}', '{}', false),
  ('a2040404-0404-4404-8404-a20404040404', 'authenticated', 'authenticated',
   'pub-parent@example.com', 'dummy', now(), now(), now(), '{}', '{}', false)
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.tenants (id, name, slug, status, expires_at) VALUES
  ('b2010101-0101-4101-8101-b20101010101', 'Publish Test', 'publish-test', 'active', NULL)
ON CONFLICT (id) DO NOTHING;

-- Permissions the test needs (seeded by 005; re-assert for robustness).
INSERT INTO public.permissions (code, name, module) VALUES
  ('exams.update', 'Update Exams', 'exams'),
  ('results.enter', 'Enter Results', 'results'),
  ('results.edit', 'Edit Results', 'results'),
  ('results.view', 'View Results', 'results'),
  ('results.publish', 'Publish Results', 'results')
ON CONFLICT (code) DO NOTHING;

-- Role catalog rows for the fixture tenant.
INSERT INTO public.tenant_roles (tenant_id, key, display_name, display_urdu, is_active) VALUES
  ('b2010101-0101-4101-8101-b20101010101', 'tenant_owner', 'Owner', 'مالک', true),
  ('b2010101-0101-4101-8101-b20101010101', 'teacher', 'Teacher', 'استاد', true),
  ('b2010101-0101-4101-8101-b20101010101', 'viewer', 'Viewer', 'ناظر', true),
  ('b2010101-0101-4101-8101-b20101010101', 'parent', 'Parent', 'والد', true)
ON CONFLICT (tenant_id, key) DO NOTHING;

-- Grants: owner gets everything; teacher marks but cannot publish;
-- viewer only views; parent gets nothing (parent link only).
INSERT INTO public.tenant_role_permissions (tenant_role_id, permission_id)
SELECT tr.id, p.id
  FROM public.tenant_roles tr
  JOIN public.permissions p
    ON p.code IN ('exams.update', 'results.enter', 'results.edit',
                  'results.view', 'results.publish')
 WHERE tr.tenant_id = 'b2010101-0101-4101-8101-b20101010101'
   AND tr.key = 'tenant_owner'
ON CONFLICT DO NOTHING;

INSERT INTO public.tenant_role_permissions (tenant_role_id, permission_id)
SELECT tr.id, p.id
  FROM public.tenant_roles tr
  JOIN public.permissions p
    ON p.code IN ('exams.update', 'results.enter', 'results.edit',
                  'results.view')
 WHERE tr.tenant_id = 'b2010101-0101-4101-8101-b20101010101'
   AND tr.key = 'teacher'
ON CONFLICT DO NOTHING;

INSERT INTO public.tenant_role_permissions (tenant_role_id, permission_id)
SELECT tr.id, p.id
  FROM public.tenant_roles tr
  JOIN public.permissions p ON p.code = 'results.view'
 WHERE tr.tenant_id = 'b2010101-0101-4101-8101-b20101010101'
   AND tr.key = 'viewer'
ON CONFLICT DO NOTHING;

-- Memberships (validate trigger requires the role key to be an active
-- tenant_roles row — inserted above).
INSERT INTO public.tenant_memberships (tenant_id, user_id, role, is_active) VALUES
  ('b2010101-0101-4101-8101-b20101010101', 'a2010101-0101-4101-8101-a20101010101', 'tenant_owner', true),
  ('b2010101-0101-4101-8101-b20101010101', 'a2020202-0202-4202-8202-a20202020202', 'teacher', true),
  ('b2010101-0101-4101-8101-b20101010101', 'a2030303-0303-4303-8303-a20303030303', 'viewer', true),
  ('b2010101-0101-4101-8101-b20101010101', 'a2040404-0404-4404-8404-a20404040404', 'parent', true)
ON CONFLICT (user_id, tenant_id) DO UPDATE SET role = EXCLUDED.role, is_active = true;

-- Darja + class + student (column lists copied from the 047 demo seed).
-- `students.status` is deliberately NOT listed: 052 adds it with
-- DEFAULT 'active', so omitting it works whether or not 052 is applied.
INSERT INTO public.darjas (id, tenant_id, name, name_urdu, name_en, order_num, is_active, is_demo)
VALUES ('c2010101-0101-4101-8101-c20101010101', 'b2010101-0101-4101-8101-b20101010101',
        'ناظرہ قرآن', 'ناظرہ قرآن', 'Nazra Quran', 1, true, false)
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.classes (id, tenant_id, darja_id, name, capacity, is_active, is_demo)
VALUES ('c2020202-0202-4202-8202-c20202020202', 'b2010101-0101-4101-8101-b20101010101',
        'c2010101-0101-4101-8101-c20101010101', 'ناظرہ (الف)', 30, true, false)
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.students
  (id, tenant_id, roll_no, name, father_name, darja_id, class_id,
   phone, address, date_of_admit, is_active, is_demo, parent_user_id)
VALUES ('d2010101-0101-4101-8101-d20101010101', 'b2010101-0101-4101-8101-b20101010101',
        'PUB-001', 'احمد', 'محمد', 'c2010101-0101-4101-8101-c20101010101',
        'c2020202-0202-4202-8202-c20202020202', '0301-2000001', 'لاہور',
        CURRENT_DATE - 90, true, false, 'a2040404-0404-4404-8404-a20404040404')
ON CONFLICT (id) DO NOTHING;

-- Four exams, all draft: ex0 = marks-CHECK scratch, ex1 stays draft,
-- ex2 will be published, ex3 will be published then locked.
INSERT INTO public.exams (id, tenant_id, name, class_id, exam_date, total_marks, is_demo)
VALUES
  ('e2000000-0000-4000-8000-e20000000000', 'b2010101-0101-4101-8101-b20101010101',
   'Scratch', 'c2020202-0202-4202-8202-c20202020202', CURRENT_DATE, 100, false),
  ('e2010101-0101-4101-8101-e20101010101', 'b2010101-0101-4101-8101-b20101010101',
   'Draft exam', 'c2020202-0202-4202-8202-c20202020202', CURRENT_DATE, 100, false),
  ('e2020202-0202-4202-8202-e20202020202', 'b2010101-0101-4101-8101-b20101010101',
   'Publish exam', 'c2020202-0202-4202-8202-c20202020202', CURRENT_DATE, 100, false),
  ('e2030303-0303-4303-8303-e20303030303', 'b2010101-0101-4101-8101-b20101010101',
   'Lock exam', 'c2020202-0202-4202-8202-c20202020202', CURRENT_DATE, 100, false)
ON CONFLICT (id) DO NOTHING;

DO $$
DECLARE
  v_058_deployed BOOLEAN;
  v_results_cols_ok BOOLEAN;
  v_n INT;
  v_status TEXT;
BEGIN
  -- 058 is deployed iff the status column + guard trigger exist.
  SELECT EXISTS (SELECT 1 FROM information_schema.columns
                  WHERE table_schema = 'public' AND table_name = 'exams'
                    AND column_name = 'status')
     AND EXISTS (SELECT 1 FROM pg_trigger t
                  JOIN pg_class c ON c.oid = t.tgrelid
                 WHERE t.tgname = 'trg_exams_status_guard'
                   AND c.relname = 'exams'
                   AND c.relnamespace = 'public'::regnamespace)
     AND EXISTS (SELECT 1 FROM pg_proc
                  WHERE proname = 'grade_bands_valid'
                    AND pronamespace = 'public'::regnamespace)
    INTO v_058_deployed;
  IF NOT COALESCE(v_058_deployed, FALSE) THEN
    RAISE NOTICE 'SKIP: 058 exam publish/grade-bands not deployed';
    RETURN;
  END IF;

  -- Legacy results/students shape check (no CREATE TABLE in repo).
  SELECT EXISTS (SELECT 1 FROM information_schema.columns
                  WHERE table_schema = 'public' AND table_name = 'results'
                    AND column_name IN ('exam_id', 'student_id', 'subject',
                                        'marks_obtained', 'total_marks')
                  GROUP BY table_name
                 HAVING count(*) = 5)
     AND EXISTS (SELECT 1 FROM information_schema.columns
                  WHERE table_schema = 'public' AND table_name = 'students'
                    AND column_name = 'parent_user_id')
    INTO v_results_cols_ok;
  IF NOT COALESCE(v_results_cols_ok, FALSE) THEN
    RAISE NOTICE 'SKIP (e/g/h): results/students legacy columns incomplete — '
                 'exam-status and grade-bands sections still run';
  END IF;

  -- ── (a) status CHECK exists; bogus status rejected ─────────────
  IF NOT EXISTS (SELECT 1 FROM pg_constraint
                  WHERE conname = 'chk_exams_status_values') THEN
    RAISE EXCEPTION 'FAIL (a0): chk_exams_status_values missing';
  END IF;
  RAISE NOTICE 'PASS (a0): chk_exams_status_values present';
  BEGIN
    UPDATE public.exams SET status = 'bogus'
     WHERE id = 'e2010101-0101-4101-8101-e20101010101';
    RAISE EXCEPTION 'FAIL (a1): bogus exam status was accepted';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL (a1)%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS (a1): bogus exam status rejected: %', SQLERRM;
  END;

  -- ── (f) grade_bands shape CHECK ────────────────────────────────
  BEGIN
    UPDATE public.tenant_settings
       SET grade_bands = '"not an array"'::jsonb
     WHERE tenant_id = 'b2010101-0101-4101-8101-b20101010101';
    RAISE EXCEPTION 'FAIL (f1): grade_bands accepted a non-array';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL (f1)%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS (f1): non-array grade_bands rejected: %', SQLERRM;
  END;
  BEGIN
    UPDATE public.tenant_settings
       SET grade_bands = '[]'::jsonb
     WHERE tenant_id = 'b2010101-0101-4101-8101-b20101010101';
    RAISE EXCEPTION 'FAIL (f2): grade_bands accepted an empty array';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL (f2)%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS (f2): empty grade_bands rejected: %', SQLERRM;
  END;
  BEGIN
    UPDATE public.tenant_settings
       SET grade_bands = '[{"min": 50, "label": "D"}, {"min": 90, "label": "A+"}]'::jsonb
     WHERE tenant_id = 'b2010101-0101-4101-8101-b20101010101';
    RAISE EXCEPTION 'FAIL (f3): grade_bands accepted non-decreasing mins';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL (f3)%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS (f3): non-decreasing grade_bands rejected: %', SQLERRM;
  END;
  BEGIN
    UPDATE public.tenant_settings
       SET grade_bands = '[{"min": 101, "label": "A+"}, {"min": 0, "label": "F"}]'::jsonb
     WHERE tenant_id = 'b2010101-0101-4101-8101-b20101010101';
    RAISE EXCEPTION 'FAIL (f4): grade_bands accepted min > 100';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL (f4)%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS (f4): min > 100 rejected: %', SQLERRM;
  END;
  BEGIN
    UPDATE public.tenant_settings
       SET grade_bands = '[{"min": 90, "label": ""}, {"min": 0, "label": "F"}]'::jsonb
     WHERE tenant_id = 'b2010101-0101-4101-8101-b20101010101';
    RAISE EXCEPTION 'FAIL (f5): grade_bands accepted an empty label';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL (f5)%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS (f5): empty label rejected: %', SQLERRM;
  END;
  -- Positive controls: a valid custom scale and NULL both store.
  UPDATE public.tenant_settings
     SET grade_bands = '[{"min": 85, "label": "ممتاز"}, {"min": 60, "label": "اوسط"}, {"min": 0, "label": "کمزور"}]'::jsonb
   WHERE tenant_id = 'b2010101-0101-4101-8101-b20101010101';
  RAISE NOTICE 'PASS (f6): valid custom grade_bands accepted';
  UPDATE public.tenant_settings
     SET grade_bands = NULL
   WHERE tenant_id = 'b2010101-0101-4101-8101-b20101010101';
  RAISE NOTICE 'PASS (f7): NULL grade_bands accepted (product default)';

  IF NOT COALESCE(v_results_cols_ok, FALSE) THEN
    RETURN;
  END IF;

  -- Results rows for ex1 (draft), ex2 (to publish), ex3 (to lock).
  INSERT INTO public.results (id, tenant_id, exam_id, student_id, subject,
                              marks_obtained, total_marks)
  VALUES
    ('f2010101-0101-4101-8101-f20101010101', 'b2010101-0101-4101-8101-b20101010101',
     'e2010101-0101-4101-8101-e20101010101', 'd2010101-0101-4101-8101-d20101010101',
     'Quran', 80, 100),
    ('f2020202-0202-4202-8202-f20202020202', 'b2010101-0101-4101-8101-b20101010101',
     'e2020202-0202-4202-8202-e20202020202', 'd2010101-0101-4101-8101-d20101010101',
     'Quran', 75, 100),
    ('f2030303-0303-4303-8303-f20303030303', 'b2010101-0101-4101-8101-b20101010101',
     'e2030303-0303-4303-8303-e20303030303', 'd2010101-0101-4101-8101-d20101010101',
     'Quran', 70, 100)
  ON CONFLICT (id) DO NOTHING;

  -- ── (e) marks CHECK (042 strengthened by 058) ──────────────────
  BEGIN
    INSERT INTO public.results (id, tenant_id, exam_id, student_id, subject,
                                marks_obtained, total_marks)
    VALUES ('f2000001-0000-4000-8000-f20000000001', 'b2010101-0101-4101-8101-b20101010101',
            'e2000000-0000-4000-8000-e20000000000', 'd2010101-0101-4101-8101-d20101010101',
            'Quran', 101, 100);
    RAISE EXCEPTION 'FAIL (e1): marks above max were accepted';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL (e1)%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS (e1): marks above max rejected: %', SQLERRM;
  END;
  BEGIN
    INSERT INTO public.results (id, tenant_id, exam_id, student_id, subject,
                                marks_obtained, total_marks)
    VALUES ('f2000002-0000-4000-8000-f20000000002', 'b2010101-0101-4101-8101-b20101010101',
            'e2000000-0000-4000-8000-e20000000000', 'd2010101-0101-4101-8101-d20101010101',
            'Quran', -5, 100);
    RAISE EXCEPTION 'FAIL (e2): negative marks were accepted';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL (e2)%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS (e2): negative marks rejected: %', SQLERRM;
  END;
  BEGIN
    INSERT INTO public.results (id, tenant_id, exam_id, student_id, subject,
                                marks_obtained, total_marks)
    VALUES ('f2000003-0000-4000-8000-f20000000003', 'b2010101-0101-4101-8101-b20101010101',
            'e2000000-0000-4000-8000-e20000000000', 'd2010101-0101-4101-8101-d20101010101',
            'Quran', NULL, 100);
    RAISE EXCEPTION 'FAIL (e3): NULL marks_obtained was accepted (058 NULL guard)';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL (e3)%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS (e3): NULL marks_obtained rejected: %', SQLERRM;
  END;
  BEGIN
    INSERT INTO public.results (id, tenant_id, exam_id, student_id, subject,
                                marks_obtained, total_marks)
    VALUES ('f2000004-0000-4000-8000-f20000000004', 'b2010101-0101-4101-8101-b20101010101',
            'e2000000-0000-4000-8000-e20000000000', 'd2010101-0101-4101-8101-d20101010101',
            'Quran', 50, NULL);
    RAISE EXCEPTION 'FAIL (e4): NULL total_marks was accepted (058 NULL guard)';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL (e4)%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS (e4): NULL total_marks rejected: %', SQLERRM;
  END;
  INSERT INTO public.results (id, tenant_id, exam_id, student_id, subject,
                              marks_obtained, total_marks)
  VALUES ('f2000005-0000-4000-8000-f20000000005', 'b2010101-0101-4101-8101-b20101010101',
          'e2000000-0000-4000-8000-e20000000000', 'd2010101-0101-4101-8101-d20101010101',
          'Quran', 100, 100)
  ON CONFLICT (id) DO NOTHING;
  RAISE NOTICE 'PASS (e5): boundary marks (100 of 100) accepted';
  DELETE FROM public.results
   WHERE id = 'f2000005-0000-4000-8000-f20000000005';

  -- ── (g1) RLS before any publish: drafts hidden from viewers ───
  -- Viewer (results.view only): sees nothing yet.
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', 'a2030303-0303-4303-8303-a20303030303',
                       'role', 'authenticated')::text, true);
  SELECT count(*) INTO v_n FROM public.results
   WHERE exam_id IN ('e2010101-0101-4101-8101-e20101010101',
                     'e2020202-0202-4202-8202-e20202020202',
                     'e2030303-0303-4303-8303-e20303030303');
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'FAIL (g1a): viewer saw % draft result rows before publish', v_n;
  END IF;
  RAISE NOTICE 'PASS (g1a): viewer sees 0 draft rows before publish';
  -- Parent (parent link, no results.view): also nothing yet.
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', 'a2040404-0404-4404-8404-a20404040404',
                       'role', 'authenticated')::text, true);
  SELECT count(*) INTO v_n FROM public.results
   WHERE exam_id IN ('e2010101-0101-4101-8101-e20101010101',
                     'e2020202-0202-4202-8202-e20202020202',
                     'e2030303-0303-4303-8303-e20303030303');
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'FAIL (g1b): parent saw % draft result rows before publish', v_n;
  END IF;
  RAISE NOTICE 'PASS (g1b): parent sees 0 draft rows before publish';
  -- Marker (results.enter): sees all three drafts (entry + review).
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', 'a2020202-0202-4202-8202-a20202020202',
                       'role', 'authenticated')::text, true);
  SELECT count(*) INTO v_n FROM public.results
   WHERE exam_id IN ('e2010101-0101-4101-8101-e20101010101',
                     'e2020202-0202-4202-8202-e20202020202',
                     'e2030303-0303-4303-8303-e20303030303');
  IF v_n <> 3 THEN
    RAISE EXCEPTION 'FAIL (g1c): marker saw % of 3 draft rows (entry path broken)', v_n;
  END IF;
  RAISE NOTICE 'PASS (g1c): marker still sees all 3 draft rows';
  RESET ROLE;

  -- ── (b) happy path as the publisher ────────────────────────────
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', 'a2010101-0101-4101-8101-a20101010101',
                       'role', 'authenticated')::text, true);
  UPDATE public.exams SET status = 'published'
   WHERE id = 'e2020202-0202-4202-8202-e20202020202';
  SELECT status INTO v_status FROM public.exams
   WHERE id = 'e2020202-0202-4202-8202-e20202020202';
  IF v_status <> 'published' THEN
    RAISE EXCEPTION 'FAIL (b1): publish did not stick (status=%)', v_status;
  END IF;
  RAISE NOTICE 'PASS (b1): draft→published succeeds for results.publish holder';
  UPDATE public.exams SET status = 'published'
   WHERE id = 'e2030303-0303-4303-8303-e20303030303';
  UPDATE public.exams SET status = 'locked'
   WHERE id = 'e2030303-0303-4303-8303-e20303030303';
  SELECT status INTO v_status FROM public.exams
   WHERE id = 'e2030303-0303-4303-8303-e20303030303';
  IF v_status <> 'locked' THEN
    RAISE EXCEPTION 'FAIL (b2): lock did not stick (status=%)', v_status;
  END IF;
  RAISE NOTICE 'PASS (b2): published→locked succeeds for results.publish holder';
  RESET ROLE;

  -- ── (c) illegal transitions raise ──────────────────────────────
  BEGIN
    UPDATE public.exams SET status = 'draft'
     WHERE id = 'e2020202-0202-4202-8202-e20202020202';
    RAISE EXCEPTION 'FAIL (c1): published→draft (unpublish) was allowed';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL (c1)%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS (c1): published→draft blocked: %', SQLERRM;
  END;
  BEGIN
    UPDATE public.exams SET status = 'published'
     WHERE id = 'e2030303-0303-4303-8303-e20303030303';
    RAISE EXCEPTION 'FAIL (c2): locked→published (unlock) was allowed';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL (c2)%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS (c2): locked→published blocked: %', SQLERRM;
  END;
  BEGIN
    UPDATE public.exams SET status = 'locked'
     WHERE id = 'e2010101-0101-4101-8101-e20101010101';
    RAISE EXCEPTION 'FAIL (c3): draft→locked (skipping publish) was allowed';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL (c3)%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS (c3): draft→locked blocked: %', SQLERRM;
  END;
  BEGIN
    INSERT INTO public.exams (id, tenant_id, name, class_id, exam_date,
                              total_marks, is_demo, status)
    VALUES ('e2000006-0000-4000-8000-e20000000006', 'b2010101-0101-4101-8101-b20101010101',
            'Born published', 'c2020202-0202-4202-8202-c20202020202',
            CURRENT_DATE, 100, false, 'published');
    RAISE EXCEPTION 'FAIL (c4): INSERT with status=published was allowed';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL (c4)%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS (c4): INSERT with non-draft status blocked: %', SQLERRM;
  END;

  -- ── (d) publish permission: marker cannot publish ─────────────
  -- The marker holds exams.update (so the RLS UPDATE policy passes)
  -- but not results.publish, so the trigger must stop the transition.
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', 'a2020202-0202-4202-8202-a20202020202',
                       'role', 'authenticated')::text, true);
  BEGIN
    UPDATE public.exams SET status = 'published'
     WHERE id = 'e2010101-0101-4101-8101-e20101010101';
    RAISE EXCEPTION 'FAIL (d): marker without results.publish published an exam';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL (d)%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS (d): publish without results.publish blocked: %', SQLERRM;
  END;
  RESET ROLE;
  SELECT status INTO v_status FROM public.exams
   WHERE id = 'e2010101-0101-4101-8101-e20101010101';
  IF v_status <> 'draft' THEN
    RAISE EXCEPTION 'FAIL (d2): ex1 left draft by the blocked publish (status=%)', v_status;
  END IF;
  RAISE NOTICE 'PASS (d2): blocked publish left the exam draft';

  -- ── (h) locked-exam results guard ─────────────────────────────
  BEGIN
    INSERT INTO public.results (id, tenant_id, exam_id, student_id, subject,
                                marks_obtained, total_marks)
    VALUES ('f2030304-0303-4303-8303-f20303030304', 'b2010101-0101-4101-8101-b20101010101',
            'e2030303-0303-4303-8303-e20303030303', 'd2010101-0101-4101-8101-d20101010101',
            'Quran', 60, 100);
    RAISE EXCEPTION 'FAIL (h1): INSERT into a locked exam was allowed';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL (h1)%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS (h1): INSERT into locked exam blocked: %', SQLERRM;
  END;
  BEGIN
    UPDATE public.results SET marks_obtained = 71
     WHERE id = 'f2030303-0303-4303-8303-f20303030303';
    RAISE EXCEPTION 'FAIL (h2): UPDATE on a locked exam was allowed';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL (h2)%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS (h2): UPDATE on locked exam blocked: %', SQLERRM;
  END;
  BEGIN
    UPDATE public.results SET deleted_at = now()
     WHERE id = 'f2030303-0303-4303-8303-f20303030303';
    RAISE EXCEPTION 'FAIL (h3): soft-delete on a locked exam was allowed';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL (h3)%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS (h3): soft-delete on locked exam blocked: %', SQLERRM;
  END;
  BEGIN
    DELETE FROM public.results
     WHERE id = 'f2030303-0303-4303-8303-f20303030303';
    RAISE EXCEPTION 'FAIL (h4): DELETE on a locked exam was allowed';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL (h4)%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS (h4): DELETE on locked exam blocked: %', SQLERRM;
  END;
  -- Positive controls: a merely published exam still accepts writes.
  INSERT INTO public.results (id, tenant_id, exam_id, student_id, subject,
                              marks_obtained, total_marks)
  VALUES ('f2020204-0202-4202-8202-f20202020204', 'b2010101-0101-4101-8101-b20101010101',
          'e2020202-0202-4202-8202-e20202020202', 'd2010101-0101-4101-8101-d20101010101',
          'Quran', 65, 100)
  ON CONFLICT (id) DO NOTHING;
  RAISE NOTICE 'PASS (h5a): INSERT into a published (unlocked) exam allowed';
  UPDATE public.results SET marks_obtained = 76
   WHERE id = 'f2020202-0202-4202-8202-f20202020202';
  RAISE NOTICE 'PASS (h5b): UPDATE on a published (unlocked) exam allowed';
  DELETE FROM public.results
   WHERE id = 'f2020204-0202-4202-8202-f20202020204';

  -- ── (g2) RLS after publish/lock ───────────────────────────────
  -- Viewer: sees the published + locked rows, not the draft one.
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', 'a2030303-0303-4303-8303-a20303030303',
                       'role', 'authenticated')::text, true);
  SELECT count(*) INTO v_n FROM public.results
   WHERE exam_id = 'e2010101-0101-4101-8101-e20101010101';
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'FAIL (g2a): viewer saw % rows of the still-draft exam', v_n;
  END IF;
  SELECT count(*) INTO v_n FROM public.results
   WHERE exam_id = 'e2020202-0202-4202-8202-e20202020202';
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'FAIL (g2b): viewer saw % rows of the published exam (want 1)', v_n;
  END IF;
  SELECT count(*) INTO v_n FROM public.results
   WHERE exam_id = 'e2030303-0303-4303-8303-e20303030303';
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'FAIL (g2c): viewer saw % rows of the locked exam (want 1)', v_n;
  END IF;
  RAISE NOTICE 'PASS (g2a–c): viewer sees published + locked, not draft';
  -- Parent: same visibility, through the parent link alone.
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', 'a2040404-0404-4404-8404-a20404040404',
                       'role', 'authenticated')::text, true);
  SELECT count(*) INTO v_n FROM public.results
   WHERE exam_id IN ('e2010101-0101-4101-8101-e20101010101',
                     'e2020202-0202-4202-8202-e20202020202',
                     'e2030303-0303-4303-8303-e20303030303');
  IF v_n <> 2 THEN
    RAISE EXCEPTION 'FAIL (g2d): parent saw % rows (want published + locked = 2)', v_n;
  END IF;
  RAISE NOTICE 'PASS (g2d): parent sees published + locked through the parent link';
  RESET ROLE;
END $$;

ROLLBACK;
