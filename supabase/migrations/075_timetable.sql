-- ═══════════════════════════════════════════════════════════════════
-- 075_timetable.sql — Phase 15a: timetable / routine builder
-- (نظام الاوقات)
--
-- Periods are the madrasa's daily routine slots (Fajr sabaq,
-- lessons, breaks); entries place a subject + teacher + room for
-- one class in one period on one weekday. Periods are deliberately
-- INDEPENDENT of attendance timings (068): a timing is a register
-- (who was present at Fajr/Asr), a period is a lesson slot — a
-- madrasa may run eight periods inside two attendance timings, so
-- coupling them would force fake registers or fake periods.
--
-- Write path mirrors the daily records (067) / homework (073):
-- direct Supabase writes, RLS-enforced, upsert on
-- UNIQUE(tenant_id, class_id, period_id, weekday) so cell saves
-- are idempotent and retryable. Not a sync_apply entity (that
-- needs a Drift migration + codegen + sync_apply redefinition);
-- consequence, stated honestly in the UI: editing requires
-- connectivity.
--
-- Clash detection is structural, not UI-only:
--   * same teacher, same period+weekday, two classes →
--     ux_timetable_teacher_clash (partial unique).
--   * same room (case/space-insensitive), same period+weekday →
--     ux_timetable_room_clash (partial unique on expression).
-- The client maps the unique-violation to a clear Urdu message;
-- the indexes are the enforcement.
--
-- Cross-tenant links blocked structurally (068/070/073 pattern):
-- composite FKs (class_id, tenant_id) -> classes(id, tenant_id)
-- [anchor from 073], (period_id, tenant_id) ->
-- timetable_periods(id, tenant_id), (teacher_id, tenant_id) ->
-- staff(id, tenant_id) [anchor from 072].
--
-- RLS mirrors 073 + the 069 guardian alignment:
--   * periods SELECT: timetable.view, OR guardian of any student
--     (periods are the tenant-wide routine a parent needs to read
--     their child's timetable).
--   * entries SELECT: timetable.view, OR guardian of a student
--     in that class (own child's class timetable only).
--   * INSERT/UPDATE/DELETE (both tables): timetable.manage.
--     Unlike homework, DELETE exists: removing a period/entry is
--     ordinary timetable editing.
-- Tenant identity/authority comes from the trusted auth context
-- (is_tenant_member + tenant_has_permission); a client-supplied
-- tenant_id alone grants nothing. Function grants untouched
-- (065/066 posture preserved).
--
-- Permission codes (seeded with the 019 label columns):
--   timetable.view / timetable.manage
-- Grants:
--   * both: tenant_owner, tenant_admin, mohtamim, naib_mohtamim
--     ("all tenant codes"), nazim_aala, nazim_taleem.
--   * timetable.view: attendance.view holders (teacher, ustad,
--     ustad_hifz, staff, principal, nazim_hifz,
--     nazim_darul_iqama, warden, hr_incharge).
-- Existing tenants get the codes via the 054 per-tenant backfill;
-- new tenants via provision_role_templates (021).
--
-- Idempotent: CREATE TABLE/INDEX IF NOT EXISTS, DROP POLICY/TRIGGER
-- IF EXISTS + CREATE, ON CONFLICT DO NOTHING throughout.
-- ═══════════════════════════════════════════════════════════════════

-- ── tables ───────────────────────────────────────────────────────

CREATE TABLE IF NOT EXISTS public.timetable_periods (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name        TEXT NOT NULL CHECK (char_length(btrim(name)) > 0),
  start_time  TIME NOT NULL,
  end_time    TIME NOT NULL,
  sort_order  INT NOT NULL DEFAULT 0,
  is_break    BOOLEAN NOT NULL DEFAULT FALSE,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT timetable_periods_id_tenant_unique UNIQUE (id, tenant_id),
  CONSTRAINT timetable_periods_time_order CHECK (end_time > start_time)
);

CREATE TABLE IF NOT EXISTS public.timetable_entries (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  class_id    UUID NOT NULL,
  period_id   UUID NOT NULL,
  -- ISO weekday: 1 = Monday … 7 = Sunday (Dart DateTime.weekday).
  weekday     SMALLINT NOT NULL CHECK (weekday BETWEEN 1 AND 7),
  subject     TEXT NOT NULL CHECK (char_length(btrim(subject)) > 0),
  teacher_id  UUID,
  room        TEXT,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT timetable_entries_id_tenant_unique UNIQUE (id, tenant_id),
  CONSTRAINT ux_timetable_entry_cell
    UNIQUE (tenant_id, class_id, period_id, weekday),
  CONSTRAINT timetable_entries_class_tenant_fk
    FOREIGN KEY (class_id, tenant_id)
    REFERENCES public.classes (id, tenant_id) ON DELETE CASCADE,
  CONSTRAINT timetable_entries_period_tenant_fk
    FOREIGN KEY (period_id, tenant_id)
    REFERENCES public.timetable_periods (id, tenant_id) ON DELETE CASCADE,
  CONSTRAINT timetable_entries_teacher_tenant_fk
    FOREIGN KEY (teacher_id, tenant_id)
    REFERENCES public.staff (id, tenant_id) ON DELETE SET NULL (teacher_id)
);

-- Clash guards: one teacher / one room cannot be in two classes
-- in the same period on the same weekday.
CREATE UNIQUE INDEX IF NOT EXISTS ux_timetable_teacher_clash
  ON public.timetable_entries (tenant_id, teacher_id, period_id, weekday)
  WHERE teacher_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS ux_timetable_room_clash
  ON public.timetable_entries
     (tenant_id, lower(btrim(room)), period_id, weekday)
  WHERE room IS NOT NULL AND btrim(room) <> '';

CREATE INDEX IF NOT EXISTS idx_timetable_periods_tenant_sort
  ON public.timetable_periods (tenant_id, sort_order);
CREATE INDEX IF NOT EXISTS idx_timetable_entries_tenant_class
  ON public.timetable_entries (tenant_id, class_id, weekday);
CREATE INDEX IF NOT EXISTS idx_timetable_entries_tenant_teacher
  ON public.timetable_entries (tenant_id, teacher_id, weekday);

-- ── updated_at triggers (063 pattern: shared set_updated_at()) ───
DROP TRIGGER IF EXISTS timetable_periods_set_updated_at
  ON public.timetable_periods;
CREATE TRIGGER timetable_periods_set_updated_at
  BEFORE UPDATE ON public.timetable_periods
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS timetable_entries_set_updated_at
  ON public.timetable_entries;
CREATE TRIGGER timetable_entries_set_updated_at
  BEFORE UPDATE ON public.timetable_entries
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ── permission codes ─────────────────────────────────────────────
INSERT INTO public.permissions
  (code, name, module, description, label_urdu, category_urdu, sort_order)
VALUES
  ('timetable.view',   'View Timetable',   'timetable',
   'Read class timetables and the daily routine',
   'نظام الاوقات دیکھنا', 'تعلیم', 8),
  ('timetable.manage', 'Manage Timetable', 'timetable',
   'Create and edit periods and timetable entries',
   'نظام الاوقات ترتیب دینا', 'تعلیم', 9)
ON CONFLICT (code) DO NOTHING;

-- Label backfill safety net (054 pattern).
UPDATE public.permissions SET label_urdu = 'نظام الاوقات دیکھنا',
  category_urdu = 'تعلیم', sort_order = 8 WHERE code = 'timetable.view';
UPDATE public.permissions SET label_urdu = 'نظام الاوقات ترتیب دینا',
  category_urdu = 'تعلیم', sort_order = 9 WHERE code = 'timetable.manage';

-- ── global grants (see header) ───────────────────────────────────
-- Both codes: "all tenant codes" roles + nazim_aala + nazim_taleem.
INSERT INTO public.role_permissions (role_id, permission_id)
SELECT r.id, p.id
  FROM public.roles r
 CROSS JOIN public.permissions p
 WHERE r.name IN ('tenant_owner', 'tenant_admin', 'mohtamim',
                  'naib_mohtamim', 'nazim_aala', 'nazim_taleem')
   AND p.code IN ('timetable.view', 'timetable.manage')
ON CONFLICT (role_id, permission_id) DO NOTHING;

-- timetable.view: attendance.view holders (005 + 019).
INSERT INTO public.role_permissions (role_id, permission_id)
SELECT r.id, p.id
  FROM public.roles r
 CROSS JOIN public.permissions p
 WHERE r.name IN ('teacher', 'ustad', 'ustad_hifz', 'staff',
                  'principal', 'nazim_hifz', 'nazim_darul_iqama',
                  'warden', 'hr_incharge')
   AND p.code = 'timetable.view'
ON CONFLICT (role_id, permission_id) DO NOTHING;

-- ── per-tenant backfill (054 pattern) ────────────────────────────
INSERT INTO public.tenant_role_permissions (tenant_role_id, permission_id)
SELECT tr.id, p.id
  FROM public.tenant_roles tr
  JOIN public.roles r             ON r.name = tr.template_key
  JOIN public.role_permissions rp ON rp.role_id = r.id
  JOIN public.permissions p       ON p.id = rp.permission_id
 WHERE p.code IN ('timetable.view', 'timetable.manage')
ON CONFLICT (tenant_role_id, permission_id) DO NOTHING;

-- ── RLS ──────────────────────────────────────────────────────────
ALTER TABLE public.timetable_periods ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.timetable_entries ENABLE ROW LEVEL SECURITY;

-- Table privileges: RLS does the real gating (018 pattern).
-- DELETE is granted because timetable editing needs it; the
-- DELETE policies below gate it on timetable.manage.
REVOKE ALL ON public.timetable_periods FROM PUBLIC, anon;
REVOKE ALL ON public.timetable_entries FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE, DELETE
  ON public.timetable_periods TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE
  ON public.timetable_entries TO authenticated;

-- periods — timetable.view, or a guardian (tenant-wide routine
-- needed to read their child's class timetable).
DROP POLICY IF EXISTS timetable_periods_select_tenant
  ON public.timetable_periods;
CREATE POLICY timetable_periods_select_tenant
  ON public.timetable_periods
  FOR SELECT USING (
    public.is_platform_admin()
    OR (
      public.is_tenant_member(timetable_periods.tenant_id)
      AND (
        public.tenant_has_permission(
          timetable_periods.tenant_id, 'timetable.view')
        OR EXISTS (
          SELECT 1 FROM public.students s
          WHERE s.tenant_id = timetable_periods.tenant_id
            AND public.is_guardian_of(timetable_periods.tenant_id, s.id)
        )
      )
    )
  );
DROP POLICY IF EXISTS timetable_periods_insert_tenant
  ON public.timetable_periods;
CREATE POLICY timetable_periods_insert_tenant
  ON public.timetable_periods
  FOR INSERT WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(timetable_periods.tenant_id)
        AND public.tenant_has_permission(
          timetable_periods.tenant_id, 'timetable.manage'))
  );
DROP POLICY IF EXISTS timetable_periods_update_tenant
  ON public.timetable_periods;
CREATE POLICY timetable_periods_update_tenant
  ON public.timetable_periods
  FOR UPDATE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(timetable_periods.tenant_id)
        AND public.tenant_has_permission(
          timetable_periods.tenant_id, 'timetable.manage'))
  ) WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(timetable_periods.tenant_id)
        AND public.tenant_has_permission(
          timetable_periods.tenant_id, 'timetable.manage'))
  );
DROP POLICY IF EXISTS timetable_periods_delete_tenant
  ON public.timetable_periods;
CREATE POLICY timetable_periods_delete_tenant
  ON public.timetable_periods
  FOR DELETE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(timetable_periods.tenant_id)
        AND public.tenant_has_permission(
          timetable_periods.tenant_id, 'timetable.manage'))
  );

-- entries — timetable.view, or a guardian whose child sits in
-- the class (own child's class timetable only).
DROP POLICY IF EXISTS timetable_entries_select_tenant
  ON public.timetable_entries;
CREATE POLICY timetable_entries_select_tenant
  ON public.timetable_entries
  FOR SELECT USING (
    public.is_platform_admin()
    OR (
      public.is_tenant_member(timetable_entries.tenant_id)
      AND (
        public.tenant_has_permission(
          timetable_entries.tenant_id, 'timetable.view')
        OR EXISTS (
          SELECT 1 FROM public.students s
          WHERE s.class_id = timetable_entries.class_id
            AND s.tenant_id = timetable_entries.tenant_id
            AND public.is_guardian_of(timetable_entries.tenant_id, s.id)
        )
      )
    )
  );
DROP POLICY IF EXISTS timetable_entries_insert_tenant
  ON public.timetable_entries;
CREATE POLICY timetable_entries_insert_tenant
  ON public.timetable_entries
  FOR INSERT WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(timetable_entries.tenant_id)
        AND public.tenant_has_permission(
          timetable_entries.tenant_id, 'timetable.manage'))
  );
DROP POLICY IF EXISTS timetable_entries_update_tenant
  ON public.timetable_entries;
CREATE POLICY timetable_entries_update_tenant
  ON public.timetable_entries
  FOR UPDATE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(timetable_entries.tenant_id)
        AND public.tenant_has_permission(
          timetable_entries.tenant_id, 'timetable.manage'))
  ) WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(timetable_entries.tenant_id)
        AND public.tenant_has_permission(
          timetable_entries.tenant_id, 'timetable.manage'))
  );
DROP POLICY IF EXISTS timetable_entries_delete_tenant
  ON public.timetable_entries;
CREATE POLICY timetable_entries_delete_tenant
  ON public.timetable_entries
  FOR DELETE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(timetable_entries.tenant_id)
        AND public.tenant_has_permission(
          timetable_entries.tenant_id, 'timetable.manage'))
  );

-- ── ledger ───────────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version)
VALUES ('075_timetable')
ON CONFLICT DO NOTHING;
