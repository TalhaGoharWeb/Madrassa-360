-- ═══════════════════════════════════════════════════════════════════
-- 058_exam_publish_and_grade_bands.sql — Wave 3 (W3D, exams + marks)
-- Audit remediation, 2026-12-10. Apply in numeric order after 057.
-- Do NOT edit earlier migrations — every fix below ships here.
--
-- Fixes (REG IDs from MASTER_ISSUE_REGISTRY.md):
--
--   REG-P2-030 — Exam "publish" was cosmetic; results went live as
--     soon as marks were entered (exam_wizard_screen.dart:903-942).
--     Real publish state, server-enforced:
--     (a) public.exams.status TEXT, CHECK (draft|published|locked),
--         default 'draft'. New exams start draft; the transition
--         trigger rejects any other initial state.
--     (b) BEFORE INSERT OR UPDATE trigger trg_exams_status_guard:
--         the only allowed transitions are draft→published and
--         published→locked (one way — no unpublish, no unlock), and a
--         status change requires `results.publish` in the exam's
--         tenant (via tenant_has_permission, 020 — platform-admin
--         bypass included). The check lives in the trigger, not in
--         sync_required_permission (032), because the sync map cannot
--         see payload deltas: the trigger fires identically for
--         sync_apply writes, direct PostgREST writes, and SQL.
--         sync_apply (016/033) needs no change: its generic
--         payload-columns logic writes any real column the client
--         sends, so `status` flows through the existing update path
--         once the column exists; the client repository enqueues it.
--     (c) BEFORE INSERT OR UPDATE OR DELETE trigger
--         trg_results_locked_exam_guard: no write (including the
--         soft-delete UPDATE) to a result whose exam is `locked`.
--         Draft and published exams still accept marks — corrections
--         stay possible until the lock step.
--     (d) RLS: results_select_tenant (007) is replaced with a
--         publish-aware policy. Holders of results.enter /
--         results.edit / results.publish still see drafts (entry +
--         pre-publish review, on any device); everyone else —
--         results.view holders and parents via the parent link — sees
--         only rows whose exam is published/locked. The sync pull
--         (PostgREST .from('results')) is governed by this policy, so
--         unpublished results never reach a viewer device. The client
--         repository mirrors the rule locally (getExamResults /
--         getStudentSubjectResults hide drafts unless
--         includeUnpublished is true — wizard only).
--
--   REG-P2-023 — Grade bands in 3 places, two scales; no marks ≤ max
--     validation anywhere.
--     (a) Server marks ≤ max ALREADY EXISTS: migration 042 added
--         chk_results_marks_sane (marks_obtained >= 0 AND total_marks
--         > 0 AND marks_obtained <= total_marks), live since the
--         029–046 batch (2026-10-04). The registry's "no validation
--         anywhere" is stale for the server: the CHECK blocks new bad
--         rows on every path (including sync_apply). This migration
--         does NOT duplicate it — it STRENGTHENS it: the 042 predicate
--         passes when either column is NULL (a CHECK only fails on
--         FALSE, and NULL AND … is NULL). The constraint is dropped
--         and re-added NOT VALID with IS NOT NULL guards, same name.
--         NOT VALID means dirty legacy rows cannot fail this file;
--         before validating, find violators:
--           SELECT id FROM public.results
--            WHERE NOT (marks_obtained IS NOT NULL
--                       AND total_marks IS NOT NULL
--                       AND marks_obtained >= 0 AND total_marks > 0
--                       AND marks_obtained <= total_marks);
--         then: ALTER TABLE public.results
--               VALIDATE CONSTRAINT chk_results_marks_sane;
--         The client repository (upsertResult) and the wizard field
--         validator enforce the same rule up front, so a bad row
--         fails fast with a clear error instead of dying at sync.
--     (b) ONE configurable per-tenant grade-band source:
--         tenant_settings.grade_bands JSONB (NULL = product default).
--         The existing per-tenant config mechanism is
--         tenant_settings (002; member read / tenant-admin write,
--         004) — no new table, no new RLS. Shape, enforced by
--         chk_tenant_settings_grade_bands via grade_bands_valid():
--           [{"min": 90, "label": "الف+"}, {"min": 80, "label": "الف"},
--            {"min": 70, "label": "ب"}, {"min": 60, "label": "ج"},
--            {"min": 50, "label": "د"}, {"min": 0, "label": "فیل"}]
--         1..12 bands, `min` a number 0..100, `label` non-empty text
--         ≤ 20 chars, `min` strictly decreasing (first-match-wins).
--         The product default above is the Urdu scale the app already
--         showed; the Dart side reads it through the single
--         GradeBands model (lib/data/models/grade_bands.dart), which
--         both result.dart and report_models.gradeFor now share —
--         the Latin A+…F copy in report_models.dart is gone.
--
--   REG-P2-005 — server part: none (client-side field validation;
--     see exam_wizard_screen.dart validateExamMark + the repository
--     and CHECK above). No DB change needed for this issue.
--
-- Legacy-table note (REG-P2-014 pattern): public.exams and
-- public.results have NO CREATE TABLE anywhere in the repo — they are
-- legacy tables. The columns used here are evidenced, not assumed:
-- results(marks_obtained, total_marks) by 042; exams(id, tenant_id,
-- name, class_id, exam_date, total_marks, is_demo) by 047/049 demo
-- seeds; results(exam_id, student_id, tenant_id) by 007 RLS and
-- 016 sync_apply. If a column is missing live, this file fails fast
-- at the first statement that needs it.
--
-- Prerequisites: 002 (tenant_settings), 007 (results RLS), 016/032/033
-- (sync_apply + permissions), 020 (tenant_has_permission), 042
-- (chk_results_marks_sane). All applied live in the 029–046 batch.
--
-- Idempotent: IF NOT EXISTS / pg_constraint / pg_trigger guards.
-- ═══════════════════════════════════════════════════════════════════


-- ── (a) exams.status ─────────────────────────────────────────────
ALTER TABLE public.exams
  ADD COLUMN IF NOT EXISTS status TEXT NOT NULL DEFAULT 'draft';

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint
                  WHERE conname = 'chk_exams_status_values') THEN
    ALTER TABLE public.exams ADD CONSTRAINT chk_exams_status_values
      CHECK (status IN ('draft', 'published', 'locked'));
  END IF;
END $$;

COMMENT ON COLUMN public.exams.status IS
  '058 (REG-P2-030): publish state machine draft → published → locked. '
  'New exams start draft; transitions + results.publish permission are '
  'enforced by trg_exams_status_guard. Results of a draft exam are '
  'hidden from viewers (RLS + client repository).';


-- ── (b) exams status-transition + publish-permission trigger ─────
CREATE OR REPLACE FUNCTION public.trg_exams_status_guard()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    -- New exams start draft; there is no legitimate "born published"
    -- path (not via the wizard, not via sync_apply, not via seeds).
    IF NEW.status IS DISTINCT FROM 'draft' THEN
      RAISE EXCEPTION 'exams: new exams start as draft (got %)', NEW.status;
    END IF;
    RETURN NEW;
  END IF;

  -- UPDATE: any other column may change freely; only a status change
  -- is guarded.
  IF OLD.status IS NOT DISTINCT FROM NEW.status THEN
    RETURN NEW;
  END IF;

  IF NOT (
    (OLD.status = 'draft' AND NEW.status = 'published')
    OR (OLD.status = 'published' AND NEW.status = 'locked')
  ) THEN
    RAISE EXCEPTION 'exams: illegal status transition % → %',
      OLD.status, NEW.status;
  END IF;

  -- Publishing / locking is a distinct authority from merely editing
  -- the exam header (exams.update): it requires results.publish.
  -- tenant_has_permission (020) includes the platform-admin bypass
  -- and honours denies + delegations.
  IF NOT public.tenant_has_permission(NEW.tenant_id, 'results.publish') THEN
    RAISE EXCEPTION 'exams: status change to % requires results.publish',
      NEW.status;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_exams_status_guard ON public.exams;
CREATE TRIGGER trg_exams_status_guard
  BEFORE INSERT OR UPDATE ON public.exams
  FOR EACH ROW EXECUTE FUNCTION public.trg_exams_status_guard();

COMMENT ON FUNCTION public.trg_exams_status_guard() IS
  '058 (REG-P2-030): exams.status may only move draft→published→locked, '
  'and only a results.publish holder may move it. Fires on every path '
  '(sync_apply, PostgREST, SQL) because it is a row trigger, not a '
  'check inside any single RPC.';


-- ── (c) locked-exam results guard ────────────────────────────────
CREATE OR REPLACE FUNCTION public.trg_results_locked_exam_guard()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_status TEXT;
BEGIN
  IF TG_OP = 'DELETE' THEN
    SELECT status INTO v_status
      FROM public.exams WHERE id = OLD.exam_id;
  ELSE
    SELECT status INTO v_status
      FROM public.exams WHERE id = NEW.exam_id;
  END IF;

  -- No parent exam row (orphan / legacy row) → no lock to enforce;
  -- the guard fails open only on a missing parent, never on a
  -- published-or-draft one.
  IF v_status = 'locked' THEN
    RAISE EXCEPTION 'results: exam % is locked; marks cannot change',
      COALESCE(OLD.exam_id, NEW.exam_id);
  END IF;

  RETURN COALESCE(NEW, OLD);
END;
$$;

DROP TRIGGER IF EXISTS trg_results_locked_exam_guard ON public.results;
CREATE TRIGGER trg_results_locked_exam_guard
  BEFORE INSERT OR UPDATE OR DELETE ON public.results
  FOR EACH ROW EXECUTE FUNCTION public.trg_results_locked_exam_guard();

COMMENT ON FUNCTION public.trg_results_locked_exam_guard() IS
  '058 (REG-P2-030): a locked exam''s results are frozen — INSERT, '
  'UPDATE (including the soft-delete UPDATE that sets deleted_at) and '
  'DELETE all raise. Draft and published exams still accept marks.';


-- ── (d) strengthen chk_results_marks_sane (042) ─────────────────
-- Same name, same rule, plus IS NOT NULL guards: the 042 predicate
-- passed when either column was NULL (CHECK fails only on FALSE).
-- NOT VALID: dirty legacy rows cannot fail this file; validate
-- separately after clearing violators (query in the header).
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_constraint
              WHERE conname = 'chk_results_marks_sane') THEN
    ALTER TABLE public.results DROP CONSTRAINT chk_results_marks_sane;
  END IF;
  ALTER TABLE public.results ADD CONSTRAINT chk_results_marks_sane
    CHECK (marks_obtained IS NOT NULL
           AND total_marks IS NOT NULL
           AND marks_obtained >= 0
           AND total_marks > 0
           AND marks_obtained <= total_marks)
    NOT VALID;
END $$;


-- ── (e) per-tenant grade bands ───────────────────────────────────
-- Shape validator: NULL = "use the product default". Otherwise a
-- JSON array of 1..12 {"min": number 0..100, "label": text 1..20}
-- objects with strictly decreasing min (first-match-wins grading).
CREATE OR REPLACE FUNCTION public.grade_bands_valid(p_bands JSONB)
RETURNS BOOLEAN
LANGUAGE plpgsql
IMMUTABLE
SET search_path = public
AS $$
DECLARE
  v_el    JSONB;
  v_min   NUMERIC;
  v_label TEXT;
  v_prev  NUMERIC := NULL;
  v_n     INT;
BEGIN
  IF p_bands IS NULL THEN
    RETURN TRUE;
  END IF;
  IF jsonb_typeof(p_bands) <> 'array' THEN
    RETURN FALSE;
  END IF;
  v_n := jsonb_array_length(p_bands);
  IF v_n < 1 OR v_n > 12 THEN
    RETURN FALSE;
  END IF;
  FOR i IN 0 .. v_n - 1 LOOP
    v_el := p_bands -> i;
    IF jsonb_typeof(v_el) <> 'object' THEN
      RETURN FALSE;
    END IF;
    IF NOT (v_el ? 'min' AND v_el ? 'label') THEN
      RETURN FALSE;
    END IF;
    IF jsonb_typeof(v_el -> 'min') <> 'number' THEN
      RETURN FALSE;
    END IF;
    v_min := (v_el ->> 'min')::numeric;
    IF v_min < 0 OR v_min > 100 THEN
      RETURN FALSE;
    END IF;
    IF v_prev IS NOT NULL AND v_min >= v_prev THEN
      RETURN FALSE;
    END IF;
    v_prev := v_min;
    IF jsonb_typeof(v_el -> 'label') <> 'string' THEN
      RETURN FALSE;
    END IF;
    v_label := btrim(v_el ->> 'label');
    IF v_label = '' OR length(v_label) > 20 THEN
      RETURN FALSE;
    END IF;
  END LOOP;
  RETURN TRUE;
END;
$$;

COMMENT ON FUNCTION public.grade_bands_valid(JSONB) IS
  '058 (REG-P2-023): shape check for tenant_settings.grade_bands. '
  'NULL = product default (Urdu scale 90 الف+ / 80 الف / 70 ب / '
  '60 ج / 50 د / 0 فیل).';

ALTER TABLE public.tenant_settings
  ADD COLUMN IF NOT EXISTS grade_bands JSONB;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint
                  WHERE conname = 'chk_tenant_settings_grade_bands') THEN
    ALTER TABLE public.tenant_settings ADD CONSTRAINT
      chk_tenant_settings_grade_bands
      CHECK (public.grade_bands_valid(grade_bands));
  END IF;
END $$;

COMMENT ON COLUMN public.tenant_settings.grade_bands IS
  '058 (REG-P2-023): per-tenant grade bands, JSONB array of '
  '{"min": <0..100>, "label": "<text>"} with strictly decreasing min. '
  'NULL = product default (Urdu scale: 90 الف+ / 80 الف / 70 ب / '
  '60 ج / 50 د / 0 فیل). Read by the app via gradeBandsProvider; '
  'edited by tenant admins under the existing tenant_settings RLS.';


-- ── (f) publish-aware results SELECT policy ──────────────────────
-- Replaces the 007 policy (same name). Who may read a results row:
--   * platform admin: everything (unchanged);
--   * tenant members holding results.enter / results.edit /
--     results.publish: everything, INCLUDING drafts — they are the
--     people who enter marks and review before publishing, on any
--     device (the sync pull is governed by this policy);
--   * everyone else (results.view holders, parents via the parent
--     link): only rows whose exam is published or locked.
-- This changes WHO sees drafts, not who may read at all: a viewer
-- without results.view (and without a parent link) still sees
-- nothing, exactly as under 007.
DROP POLICY IF EXISTS "results_select_tenant" ON public.results;
CREATE POLICY "results_select_tenant" ON public.results FOR SELECT USING (
  public.is_platform_admin()
  OR (
    public.is_tenant_member(results.tenant_id)
    AND (
      public.tenant_has_permission(results.tenant_id, 'results.enter')
      OR public.tenant_has_permission(results.tenant_id, 'results.edit')
      OR public.tenant_has_permission(results.tenant_id, 'results.publish')
      OR (
        (
          public.tenant_has_permission(results.tenant_id, 'results.view')
          OR results.student_id IN (
            SELECT s.id FROM public.students s
            WHERE s.parent_user_id = auth.uid()
              AND s.tenant_id = results.tenant_id
          )
        )
        AND EXISTS (
          SELECT 1 FROM public.exams e
          WHERE e.id = results.exam_id
            AND e.status IN ('published', 'locked')
        )
      )
    )
  )
);


-- ── ledger ───────────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version)
VALUES ('058_exam_publish_and_grade_bands')
ON CONFLICT DO NOTHING;
