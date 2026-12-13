-- ═══════════════════════════════════════════════════════════════════
-- 073_homework.sql — Phase 14f: homework / tasks (گھر کا کام)
--
-- Ustaz assigns kaam to a class; completion is tracked per student;
-- parents see their own child's class homework + own child's
-- completion only. Madrasa-realistic, not an LMS.
--
-- Two new tables:
--   homework              one assignment for one class
--   homework_completions  per-student done / not_done marking
--                         (no row = not marked yet)
--
-- Write path mirrors the daily records (067): direct Supabase
-- writes through the authenticated client, RLS-enforced, upsert on
-- UNIQUE(homework_id, student_id) so marking saves are idempotent
-- and safely retryable. Homework is deliberately NOT a sync_apply
-- entity (that needs a Drift migration + codegen + sync_apply
-- redefinition); consequence, stated honestly in the UI: assigning
-- and marking require connectivity.
--
-- Cross-tenant links are blocked structurally (068/070 pattern):
-- composite FKs (class_id, tenant_id) -> classes(id, tenant_id),
-- (homework_id, tenant_id) -> homework(id, tenant_id) and
-- (student_id, tenant_id) -> students(id, tenant_id). The two
-- legacy tables get the (id, tenant_id) unique indexes they lack;
-- id is already the PK, so the indexes cannot fail on duplicates.
--
-- RLS mirrors 067 + the 069 guardian alignment:
--   * homework SELECT: homework.view, OR the caller is guardian of
--     a student in that class (is_guardian_of, 069 — SECURITY
--     DEFINER + auth.uid()-bound, so no policy recursion).
--   * homework INSERT/UPDATE: homework.assign.
--   * completions SELECT: homework.view, OR guardian of that
--     student (own child's completion only).
--   * completions INSERT/UPDATE: homework.mark.
--   * No DELETE policy/grant anywhere (067 pattern): a wrong
--     assignment is corrected by editing it; a wrong marking is
--     flipped done <-> not_done. Parents never write.
-- Tenant identity/authority comes from the trusted auth context
-- (is_tenant_member + tenant_has_permission); a client-supplied
-- tenant_id alone grants nothing. Function grants untouched
-- (065/066 posture preserved).
--
-- Permission codes (seeded with the 019 label columns):
--   homework.view / homework.assign / homework.mark
-- Grants:
--   * all three: tenant_owner, tenant_admin, mohtamim,
--     naib_mohtamim ("all tenant codes"), nazim_aala.
--   * homework.view: attendance.view holders (teacher, ustad,
--     ustad_hifz, staff, principal, nazim_taleem, nazim_hifz,
--     nazim_darul_iqama, warden, hr_incharge).
--   * homework.assign + homework.mark: teacher, ustad, ustad_hifz
--     + the education nazims (nazim_taleem, nazim_hifz).
-- Existing tenants get the codes via the 054 per-tenant backfill;
-- new tenants via provision_role_templates (021).
--
-- Idempotent: CREATE TABLE/INDEX IF NOT EXISTS, DROP POLICY/TRIGGER
-- IF EXISTS + CREATE, ON CONFLICT DO NOTHING throughout.
-- ═══════════════════════════════════════════════════════════════════

-- ── composite-FK anchors on the legacy tables ────────────────────
CREATE UNIQUE INDEX IF NOT EXISTS ux_classes_id_tenant
  ON public.classes (id, tenant_id);
CREATE UNIQUE INDEX IF NOT EXISTS ux_students_id_tenant
  ON public.students (id, tenant_id);

-- ── tables ───────────────────────────────────────────────────────

CREATE TABLE IF NOT EXISTS public.homework (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  class_id    UUID NOT NULL,
  subject     TEXT NOT NULL CHECK (char_length(btrim(subject)) > 0),
  title       TEXT NOT NULL CHECK (char_length(btrim(title)) > 0),
  description TEXT,
  assigned_on DATE NOT NULL DEFAULT CURRENT_DATE,
  due_on      DATE NOT NULL,
  created_by  UUID,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT homework_id_tenant_unique UNIQUE (id, tenant_id),
  CONSTRAINT homework_class_tenant_fk
    FOREIGN KEY (class_id, tenant_id)
    REFERENCES public.classes (id, tenant_id) ON DELETE CASCADE,
  CONSTRAINT homework_due_not_before_assigned CHECK (due_on >= assigned_on)
);

CREATE TABLE IF NOT EXISTS public.homework_completions (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  homework_id UUID NOT NULL,
  student_id  UUID NOT NULL,
  status      TEXT NOT NULL CHECK (status IN ('done', 'not_done')),
  marked_by   UUID,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT ux_homework_completions_student
    UNIQUE (homework_id, student_id),
  CONSTRAINT homework_completions_homework_tenant_fk
    FOREIGN KEY (homework_id, tenant_id)
    REFERENCES public.homework (id, tenant_id) ON DELETE CASCADE,
  CONSTRAINT homework_completions_student_tenant_fk
    FOREIGN KEY (student_id, tenant_id)
    REFERENCES public.students (id, tenant_id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_homework_tenant_class_date
  ON public.homework (tenant_id, class_id, assigned_on);
CREATE INDEX IF NOT EXISTS idx_homework_tenant_due
  ON public.homework (tenant_id, due_on);
CREATE INDEX IF NOT EXISTS idx_homework_completions_tenant_homework
  ON public.homework_completions (tenant_id, homework_id);
CREATE INDEX IF NOT EXISTS idx_homework_completions_tenant_student
  ON public.homework_completions (tenant_id, student_id);

-- ── updated_at triggers (063 pattern: shared set_updated_at()) ───
DROP TRIGGER IF EXISTS homework_set_updated_at ON public.homework;
CREATE TRIGGER homework_set_updated_at
  BEFORE UPDATE ON public.homework
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS homework_completions_set_updated_at
  ON public.homework_completions;
CREATE TRIGGER homework_completions_set_updated_at
  BEFORE UPDATE ON public.homework_completions
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ── permission codes ─────────────────────────────────────────────
INSERT INTO public.permissions
  (code, name, module, description, label_urdu, category_urdu, sort_order)
VALUES
  ('homework.view',   'View Homework',   'homework',
   'Read class homework assignments and completion',
   'گھر کا کام دیکھنا', 'تعلیم', 5),
  ('homework.assign', 'Assign Homework', 'homework',
   'Assign and edit class homework',
   'گھر کا کام دینا', 'تعلیم', 6),
  ('homework.mark',   'Mark Homework',   'homework',
   'Mark homework completion per student',
   'گھر کا کام جانچنا', 'تعلیم', 7)
ON CONFLICT (code) DO NOTHING;

-- Label backfill safety net (054 pattern).
UPDATE public.permissions SET label_urdu = 'گھر کا کام دیکھنا',
  category_urdu = 'تعلیم', sort_order = 5 WHERE code = 'homework.view';
UPDATE public.permissions SET label_urdu = 'گھر کا کام دینا',
  category_urdu = 'تعلیم', sort_order = 6 WHERE code = 'homework.assign';
UPDATE public.permissions SET label_urdu = 'گھر کا کام جانچنا',
  category_urdu = 'تعلیم', sort_order = 7 WHERE code = 'homework.mark';

-- ── global grants (see header) ───────────────────────────────────
-- All three codes: "all tenant codes" roles + nazim_aala.
INSERT INTO public.role_permissions (role_id, permission_id)
SELECT r.id, p.id
  FROM public.roles r
 CROSS JOIN public.permissions p
 WHERE r.name IN ('tenant_owner', 'tenant_admin', 'mohtamim',
                  'naib_mohtamim', 'nazim_aala')
   AND p.code IN ('homework.view', 'homework.assign', 'homework.mark')
ON CONFLICT (role_id, permission_id) DO NOTHING;

-- homework.view: attendance.view holders (005 + 019).
INSERT INTO public.role_permissions (role_id, permission_id)
SELECT r.id, p.id
  FROM public.roles r
 CROSS JOIN public.permissions p
 WHERE r.name IN ('teacher', 'ustad', 'ustad_hifz', 'staff',
                  'principal', 'nazim_taleem', 'nazim_hifz',
                  'nazim_darul_iqama', 'warden', 'hr_incharge')
   AND p.code = 'homework.view'
ON CONFLICT (role_id, permission_id) DO NOTHING;

-- homework.assign + homework.mark: teaching roles + education nazims.
INSERT INTO public.role_permissions (role_id, permission_id)
SELECT r.id, p.id
  FROM public.roles r
 CROSS JOIN public.permissions p
 WHERE r.name IN ('teacher', 'ustad', 'ustad_hifz',
                  'nazim_taleem', 'nazim_hifz')
   AND p.code IN ('homework.assign', 'homework.mark')
ON CONFLICT (role_id, permission_id) DO NOTHING;

-- ── per-tenant backfill (054 pattern) ────────────────────────────
INSERT INTO public.tenant_role_permissions (tenant_role_id, permission_id)
SELECT tr.id, p.id
  FROM public.tenant_roles tr
  JOIN public.roles r             ON r.name = tr.template_key
  JOIN public.role_permissions rp ON rp.role_id = r.id
  JOIN public.permissions p       ON p.id = rp.permission_id
 WHERE p.code IN ('homework.view', 'homework.assign', 'homework.mark')
ON CONFLICT (tenant_role_id, permission_id) DO NOTHING;

-- ── RLS ──────────────────────────────────────────────────────────
ALTER TABLE public.homework             ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.homework_completions ENABLE ROW LEVEL SECURITY;

-- Table privileges: RLS does the real gating (018 pattern). No
-- DELETE grant and no DELETE policy — default deny (see header).
REVOKE ALL ON public.homework             FROM PUBLIC, anon;
REVOKE ALL ON public.homework_completions FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE ON public.homework             TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.homework_completions TO authenticated;

-- homework — staff with homework.view, or a guardian whose child
-- sits in the class (own child's class assignments only).
DROP POLICY IF EXISTS homework_select_tenant ON public.homework;
CREATE POLICY homework_select_tenant ON public.homework
  FOR SELECT USING (
    public.is_platform_admin()
    OR (
      public.is_tenant_member(homework.tenant_id)
      AND (
        public.tenant_has_permission(homework.tenant_id, 'homework.view')
        OR EXISTS (
          SELECT 1 FROM public.students s
          WHERE s.class_id = homework.class_id
            AND s.tenant_id = homework.tenant_id
            AND public.is_guardian_of(homework.tenant_id, s.id)
        )
      )
    )
  );
DROP POLICY IF EXISTS homework_insert_tenant ON public.homework;
CREATE POLICY homework_insert_tenant ON public.homework
  FOR INSERT WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(homework.tenant_id)
        AND public.tenant_has_permission(homework.tenant_id, 'homework.assign'))
  );
DROP POLICY IF EXISTS homework_update_tenant ON public.homework;
CREATE POLICY homework_update_tenant ON public.homework
  FOR UPDATE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(homework.tenant_id)
        AND public.tenant_has_permission(homework.tenant_id, 'homework.view'))
  ) WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(homework.tenant_id)
        AND public.tenant_has_permission(homework.tenant_id, 'homework.assign'))
  );

-- homework_completions — staff with homework.view, or the student's
-- own guardian. Writes need homework.mark; parents never write.
DROP POLICY IF EXISTS homework_completions_select_tenant
  ON public.homework_completions;
CREATE POLICY homework_completions_select_tenant
  ON public.homework_completions
  FOR SELECT USING (
    public.is_platform_admin()
    OR (
      public.is_tenant_member(homework_completions.tenant_id)
      AND (
        public.tenant_has_permission(
          homework_completions.tenant_id, 'homework.view')
        OR public.is_guardian_of(
          homework_completions.tenant_id,
          homework_completions.student_id)
      )
    )
  );
DROP POLICY IF EXISTS homework_completions_insert_tenant
  ON public.homework_completions;
CREATE POLICY homework_completions_insert_tenant
  ON public.homework_completions
  FOR INSERT WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(homework_completions.tenant_id)
        AND public.tenant_has_permission(
          homework_completions.tenant_id, 'homework.mark'))
  );
DROP POLICY IF EXISTS homework_completions_update_tenant
  ON public.homework_completions;
CREATE POLICY homework_completions_update_tenant
  ON public.homework_completions
  FOR UPDATE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(homework_completions.tenant_id)
        AND public.tenant_has_permission(
          homework_completions.tenant_id, 'homework.view'))
  ) WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(homework_completions.tenant_id)
        AND public.tenant_has_permission(
          homework_completions.tenant_id, 'homework.mark'))
  );

-- ── ledger ───────────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version)
VALUES ('073_homework')
ON CONFLICT DO NOTHING;
