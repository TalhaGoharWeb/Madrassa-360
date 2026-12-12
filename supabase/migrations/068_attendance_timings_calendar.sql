-- ════════════════════════════════════════════════════════════════════
-- 068_attendance_timings_calendar.sql
-- Phase 13c: per-timing attendance registers + academic calendar.
--
-- What this adds
--   * attendance_timings — named daily registers per tenant
--     (e.g. فجر / عصر / مغرب). Every existing tenant is backfilled
--     with ONE default timing «روزانہ» and every existing attendance
--     row is pointed at it, so a tenant that changes nothing keeps
--     exactly today's single-register behaviour. New tenants get the
--     same default from a provisioning trigger.
--   * academic_holidays — one row per special date. kind 'holiday'
--     and 'eid' are CLOSED days (no register is expected); 'event',
--     'exam' and 'ramadan' are annotated days where attendance is
--     still marked. A closed day is stored as a holiday, never as a
--     day full of absences.
--   * tenant_calendar_settings — weekly-off weekdays (ISO numbers,
--     Monday=1 … Sunday=7, matching Dart DateTime.weekday; default
--     EMPTY so existing behaviour is untouched) plus the academic
--     session name/start/end. A dedicated table (instead of columns
--     on tenant_settings) so RLS can gate writes on the new
--     calendar.manage permission rather than tenant-admin alone.
--   * attendance.timing_id — the register dimension. Nullable at the
--     column level for one reason: old app versions sync attendance
--     without timing_id. A BEFORE INSERT/UPDATE trigger fills the
--     tenant default whenever it is NULL, so in practice every row
--     carries a timing. The live unique key moves from
--     (student_id, date) [042] to
--     (tenant_id, student_id, date, timing_id).
--   * calendar.manage permission — seeded like 067 (label/category/
--     sort_order + global role grants + existing-tenant backfill +
--     provision_role_templates for new tenants). Viewing the
--     calendar rides attendance.view; editing needs calendar.manage.
--   * sync_apply redefined (057 body verbatim + ONE addition): an
--     attendance insert/update that collides with the timing-aware
--     unique key (another device already created that student's
--     register row under a different id) now returns a structured
--     already_exists conflict carrying the server row, instead of
--     raising unique_violation into the client's retry/dead-letter
--     path. The client merges attendance marks deterministically.
--     timing_id itself needs no whitelist change: sync_apply builds
--     its column list dynamically from information_schema, and the
--     composite FK (timing_id, tenant_id) → attendance_timings
--     (id, tenant_id) makes a cross-tenant timing_id impossible even
--     though sync_apply is SECURITY DEFINER and bypasses RLS.
--
-- Idempotent: safe to re-run. Nothing here deletes attendance data.
-- ════════════════════════════════════════════════════════════════════


-- ── 1. attendance_timings ───────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.attendance_timings (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name_urdu   TEXT NOT NULL,
  name_en     TEXT,
  sort_order  INT  NOT NULL DEFAULT 0,
  is_active   BOOLEAN NOT NULL DEFAULT TRUE,
  is_default  BOOLEAN NOT NULL DEFAULT FALSE,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT attendance_timings_name_urdu_nonempty
    CHECK (btrim(name_urdu) <> ''),
  -- Target for the composite FK from attendance (timing_id, tenant_id):
  -- a register row can only point at a timing of its OWN tenant.
  CONSTRAINT attendance_timings_id_tenant_unique UNIQUE (id, tenant_id)
);

-- Exactly one default register per tenant.
CREATE UNIQUE INDEX IF NOT EXISTS ux_attendance_timings_one_default
  ON public.attendance_timings (tenant_id) WHERE is_default;

-- No two ACTIVE timings share a name inside one tenant (a deactivated
-- «فجر» may be recreated later without clashing with history).
CREATE UNIQUE INDEX IF NOT EXISTS ux_attendance_timings_active_name
  ON public.attendance_timings (tenant_id, lower(btrim(name_urdu)))
  WHERE is_active;

CREATE INDEX IF NOT EXISTS idx_attendance_timings_tenant_sort
  ON public.attendance_timings (tenant_id, sort_order, created_at);

COMMENT ON TABLE public.attendance_timings IS
  'Phase 13c: named daily attendance registers per tenant (Fajr/Asr/Maghrib…). '
  'One is_default row per tenant («روزانہ» at backfill) preserves the legacy '
  'single-register behaviour; old clients that sync without timing_id are '
  'filled to the default by trigger. Deactivate, never hard-delete, a timing '
  'that has records (attendance FK is RESTRICT).';

-- ── 2. academic_holidays ────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.academic_holidays (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id    UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  holiday_date DATE NOT NULL,
  title_urdu   TEXT NOT NULL,
  kind         TEXT NOT NULL DEFAULT 'holiday'
               CHECK (kind IN ('holiday', 'event', 'exam', 'ramadan', 'eid')),
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT academic_holidays_title_nonempty CHECK (btrim(title_urdu) <> ''),
  CONSTRAINT academic_holidays_tenant_date_unique UNIQUE (tenant_id, holiday_date)
);

CREATE INDEX IF NOT EXISTS idx_academic_holidays_tenant_date
  ON public.academic_holidays (tenant_id, holiday_date);

COMMENT ON TABLE public.academic_holidays IS
  'Phase 13c: academic calendar special dates. kind holiday/eid = closed day '
  '(no register expected, never counted as absences); event/exam/ramadan = '
  'annotated day, attendance still marked.';

-- ── 3. tenant_calendar_settings ─────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.tenant_calendar_settings (
  tenant_id       UUID PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  -- ISO weekday numbers: Monday=1 … Sunday=7 (Dart DateTime.weekday).
  -- Default EMPTY: no weekly off until the madrasa configures one, so
  -- existing tenants see zero behaviour change.
  weekly_off_days INT[] NOT NULL DEFAULT '{}'::INT[],
  session_name    TEXT,
  session_start   DATE,
  session_end     DATE,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT tenant_calendar_settings_weekly_off_valid
    CHECK (weekly_off_days <@ ARRAY[1,2,3,4,5,6,7]::INT[]),
  CONSTRAINT tenant_calendar_settings_session_range
    CHECK (session_start IS NULL OR session_end IS NULL
           OR session_end >= session_start)
);

COMMENT ON TABLE public.tenant_calendar_settings IS
  'Phase 13c: weekly-off weekdays (ISO Mon=1..Sun=7, default none) and the '
  'academic session name/dates. Dedicated table so writes gate on '
  'calendar.manage via RLS (tenant_settings is tenant-admin gated).';

-- ── 4. Default timing + settings provisioning ───────────────────────
-- One helper used by the backfill, the new-tenant trigger and the
-- attendance fill trigger, so the default can never diverge.
CREATE OR REPLACE FUNCTION public.ensure_tenant_calendar_defaults(p_tenant UUID)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_timing UUID;
BEGIN
  SELECT id INTO v_timing
    FROM public.attendance_timings
   WHERE tenant_id = p_tenant AND is_default
   LIMIT 1;
  IF v_timing IS NULL THEN
    INSERT INTO public.attendance_timings
      (tenant_id, name_urdu, name_en, sort_order, is_active, is_default)
    VALUES (p_tenant, 'روزانہ', 'Daily', 0, TRUE, TRUE)
    ON CONFLICT DO NOTHING
    RETURNING id INTO v_timing;
    IF v_timing IS NULL THEN
      -- Lost a race with a concurrent provisioner; read the winner.
      SELECT id INTO v_timing
        FROM public.attendance_timings
       WHERE tenant_id = p_tenant AND is_default
       LIMIT 1;
    END IF;
  END IF;
  INSERT INTO public.tenant_calendar_settings (tenant_id)
  VALUES (p_tenant)
  ON CONFLICT (tenant_id) DO NOTHING;
  RETURN v_timing;
END;
$$;

REVOKE ALL ON FUNCTION public.ensure_tenant_calendar_defaults(UUID)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.provision_tenant_calendar()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM public.ensure_tenant_calendar_defaults(NEW.id);
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.provision_tenant_calendar()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_provision_tenant_calendar ON public.tenants;
CREATE TRIGGER trg_provision_tenant_calendar
  AFTER INSERT ON public.tenants
  FOR EACH ROW EXECUTE FUNCTION public.provision_tenant_calendar();

-- Backfill every existing tenant (idempotent).
DO $$
DECLARE
  r RECORD;
BEGIN
  FOR r IN SELECT id FROM public.tenants LOOP
    PERFORM public.ensure_tenant_calendar_defaults(r.id);
  END LOOP;
END;
$$;

-- The default register is the legacy single register: it must stay
-- active and stay the default, or old clients (which sync without a
-- timing_id and are filled to the default) would write into a hidden
-- register. Renaming it (e.g. to «فجر») is allowed.
CREATE OR REPLACE FUNCTION public.guard_default_attendance_timing()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF OLD.is_default AND (NOT NEW.is_default OR NOT NEW.is_active) THEN
    RAISE EXCEPTION
      'attendance_timings: the default timing cannot be deactivated or un-defaulted';
  END IF;
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.guard_default_attendance_timing()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_guard_default_attendance_timing
  ON public.attendance_timings;
CREATE TRIGGER trg_guard_default_attendance_timing
  BEFORE UPDATE ON public.attendance_timings
  FOR EACH ROW EXECUTE FUNCTION public.guard_default_attendance_timing();

-- updated_at touch for the other two tables.
CREATE OR REPLACE FUNCTION public.touch_academic_calendar_row()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.touch_academic_calendar_row()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_touch_academic_holidays ON public.academic_holidays;
CREATE TRIGGER trg_touch_academic_holidays
  BEFORE UPDATE ON public.academic_holidays
  FOR EACH ROW EXECUTE FUNCTION public.touch_academic_calendar_row();

DROP TRIGGER IF EXISTS trg_touch_tenant_calendar_settings
  ON public.tenant_calendar_settings;
CREATE TRIGGER trg_touch_tenant_calendar_settings
  BEFORE UPDATE ON public.tenant_calendar_settings
  FOR EACH ROW EXECUTE FUNCTION public.touch_academic_calendar_row();

-- ── 5. attendance.timing_id ─────────────────────────────────────────
ALTER TABLE public.attendance
  ADD COLUMN IF NOT EXISTS timing_id UUID;

-- Backfill existing rows to their tenant's default timing.
UPDATE public.attendance a
   SET timing_id = t.id
  FROM public.attendance_timings t
 WHERE t.tenant_id = a.tenant_id
   AND t.is_default
   AND a.timing_id IS NULL;

-- Composite FK: (timing_id, tenant_id) must match a timing OF THE
-- SAME TENANT. This is the security boundary for sync_apply (SECURITY
-- DEFINER, RLS bypassed): a payload naming another tenant's timing
-- fails the FK, whatever the client claims. RESTRICT: a timing with
-- records can never be hard-deleted out from under its history.
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conname = 'attendance_timing_tenant_fk'
       AND conrelid = 'public.attendance'::regclass
  ) THEN
    ALTER TABLE public.attendance
      ADD CONSTRAINT attendance_timing_tenant_fk
      FOREIGN KEY (timing_id, tenant_id)
      REFERENCES public.attendance_timings (id, tenant_id)
      ON DELETE RESTRICT;
  END IF;
END;
$$;

-- Fill the default when a writer omits timing_id (old app versions
-- syncing through sync_apply, direct inserts, imports). Runs BEFORE
-- the unique index check, so the filled value is what uniqueness sees.
CREATE OR REPLACE FUNCTION public.fill_attendance_timing()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.timing_id IS NULL THEN
    NEW.timing_id := public.ensure_tenant_calendar_defaults(NEW.tenant_id);
  END IF;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.fill_attendance_timing()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_fill_attendance_timing ON public.attendance;
CREATE TRIGGER trg_fill_attendance_timing
  BEFORE INSERT OR UPDATE ON public.attendance
  FOR EACH ROW EXECUTE FUNCTION public.fill_attendance_timing();

-- Timing-aware live unique key. The 042 key (student_id, date) would
-- forbid the same student appearing in Fajr AND Asr registers.
DROP INDEX IF EXISTS public.ux_attendance_live;
CREATE UNIQUE INDEX IF NOT EXISTS ux_attendance_live_timing
  ON public.attendance (tenant_id, student_id, date, timing_id)
  WHERE deleted_at IS NULL;

CREATE INDEX IF NOT EXISTS idx_attendance_tenant_date_timing
  ON public.attendance (tenant_id, date, timing_id)
  WHERE deleted_at IS NULL;

COMMENT ON COLUMN public.attendance.timing_id IS
  'Phase 13c register dimension → attendance_timings(id) of the same tenant '
  '(composite FK). NULL only transiently: trg_fill_attendance_timing fills '
  'the tenant default for writers that omit it (old clients).';

-- ── 6. calendar.manage permission (067 pattern) ─────────────────────
INSERT INTO public.permissions
  (code, name, module, description, label_urdu, category_urdu, sort_order)
VALUES
  ('calendar.manage', 'Manage Academic Calendar', 'calendar',
   'Manage attendance timings, holidays, weekly-off days and session dates',
   'تعلیمی کیلنڈر کا انتظام', 'حاضری', 5)
ON CONFLICT (code) DO NOTHING;

-- Label backfill safety net (054/067 pattern).
UPDATE public.permissions
   SET label_urdu = 'تعلیمی کیلنڈر کا انتظام',
       category_urdu = 'حاضری', sort_order = 5
 WHERE code = 'calendar.manage';

-- Global role grants: the "all tenant codes" roles + nazim_aala
-- (same tier 067 used for the hifz/namaz/tarbiyat codes).
INSERT INTO public.role_permissions (role_id, permission_id)
SELECT r.id, p.id
  FROM public.roles r
 CROSS JOIN public.permissions p
 WHERE r.name IN ('tenant_owner', 'tenant_admin', 'mohtamim',
                  'naib_mohtamim', 'nazim_aala')
   AND p.code = 'calendar.manage'
ON CONFLICT (role_id, permission_id) DO NOTHING;

-- Per-tenant backfill (054/067 pattern): existing tenants resolve
-- permissions through tenant_role_permissions, so copy the code into
-- every existing tenant role whose template holds it. The code never
-- existed before, so no tenant could have deliberately removed it.
INSERT INTO public.tenant_role_permissions (tenant_role_id, permission_id)
SELECT tr.id, p.id
  FROM public.tenant_roles tr
  JOIN public.roles r             ON r.name = tr.template_key
  JOIN public.role_permissions rp ON rp.role_id = r.id
  JOIN public.permissions p       ON p.id = rp.permission_id
 WHERE p.code = 'calendar.manage'
ON CONFLICT (tenant_role_id, permission_id) DO NOTHING;

-- New tenants get the code via provision_role_templates (021), which
-- copies from the global catalog at provisioning time — the global
-- grant above is therefore sufficient; no provisioner redefinition.

-- ── 7. RLS + grants for the new tables ──────────────────────────────
-- Viewing the calendar rides attendance.view (anyone who can see a
-- register must see which timings/holidays exist); calendar.manage
-- also reads (a manager without attendance.view still manages).
-- Writes are calendar.manage only. Platform admin bypass mirrors the
-- attendance policies. tenant_has_permission is auth.uid()-bound and
-- authenticated keeps EXECUTE on it (065) — untouched here.
ALTER TABLE public.attendance_timings       ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.academic_holidays        ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.tenant_calendar_settings ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.attendance_timings       FROM PUBLIC, anon;
REVOKE ALL ON public.academic_holidays        FROM PUBLIC, anon;
REVOKE ALL ON public.tenant_calendar_settings FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.attendance_timings
  TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.academic_holidays
  TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.tenant_calendar_settings
  TO authenticated;

DROP POLICY IF EXISTS attendance_timings_select ON public.attendance_timings;
CREATE POLICY attendance_timings_select ON public.attendance_timings
  FOR SELECT TO authenticated
  USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(tenant_id)
        AND (public.tenant_has_permission(tenant_id, 'attendance.view')
             OR public.tenant_has_permission(tenant_id, 'calendar.manage')))
  );

DROP POLICY IF EXISTS attendance_timings_insert ON public.attendance_timings;
CREATE POLICY attendance_timings_insert ON public.attendance_timings
  FOR INSERT TO authenticated
  WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(tenant_id)
        AND public.tenant_has_permission(tenant_id, 'calendar.manage'))
  );

DROP POLICY IF EXISTS attendance_timings_update ON public.attendance_timings;
CREATE POLICY attendance_timings_update ON public.attendance_timings
  FOR UPDATE TO authenticated
  USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(tenant_id)
        AND public.tenant_has_permission(tenant_id, 'calendar.manage'))
  )
  WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(tenant_id)
        AND public.tenant_has_permission(tenant_id, 'calendar.manage'))
  );

DROP POLICY IF EXISTS attendance_timings_delete ON public.attendance_timings;
CREATE POLICY attendance_timings_delete ON public.attendance_timings
  FOR DELETE TO authenticated
  USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(tenant_id)
        AND public.tenant_has_permission(tenant_id, 'calendar.manage'))
  );

DROP POLICY IF EXISTS academic_holidays_select ON public.academic_holidays;
CREATE POLICY academic_holidays_select ON public.academic_holidays
  FOR SELECT TO authenticated
  USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(tenant_id)
        AND (public.tenant_has_permission(tenant_id, 'attendance.view')
             OR public.tenant_has_permission(tenant_id, 'calendar.manage')))
  );

DROP POLICY IF EXISTS academic_holidays_insert ON public.academic_holidays;
CREATE POLICY academic_holidays_insert ON public.academic_holidays
  FOR INSERT TO authenticated
  WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(tenant_id)
        AND public.tenant_has_permission(tenant_id, 'calendar.manage'))
  );

DROP POLICY IF EXISTS academic_holidays_update ON public.academic_holidays;
CREATE POLICY academic_holidays_update ON public.academic_holidays
  FOR UPDATE TO authenticated
  USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(tenant_id)
        AND public.tenant_has_permission(tenant_id, 'calendar.manage'))
  )
  WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(tenant_id)
        AND public.tenant_has_permission(tenant_id, 'calendar.manage'))
  );

DROP POLICY IF EXISTS academic_holidays_delete ON public.academic_holidays;
CREATE POLICY academic_holidays_delete ON public.academic_holidays
  FOR DELETE TO authenticated
  USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(tenant_id)
        AND public.tenant_has_permission(tenant_id, 'calendar.manage'))
  );

DROP POLICY IF EXISTS tenant_calendar_settings_select
  ON public.tenant_calendar_settings;
CREATE POLICY tenant_calendar_settings_select
  ON public.tenant_calendar_settings
  FOR SELECT TO authenticated
  USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(tenant_id)
        AND (public.tenant_has_permission(tenant_id, 'attendance.view')
             OR public.tenant_has_permission(tenant_id, 'calendar.manage')))
  );

DROP POLICY IF EXISTS tenant_calendar_settings_insert
  ON public.tenant_calendar_settings;
CREATE POLICY tenant_calendar_settings_insert
  ON public.tenant_calendar_settings
  FOR INSERT TO authenticated
  WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(tenant_id)
        AND public.tenant_has_permission(tenant_id, 'calendar.manage'))
  );

DROP POLICY IF EXISTS tenant_calendar_settings_update
  ON public.tenant_calendar_settings;
CREATE POLICY tenant_calendar_settings_update
  ON public.tenant_calendar_settings
  FOR UPDATE TO authenticated
  USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(tenant_id)
        AND public.tenant_has_permission(tenant_id, 'calendar.manage'))
  )
  WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(tenant_id)
        AND public.tenant_has_permission(tenant_id, 'calendar.manage'))
  );

-- ── 8. sync_apply: attendance duplicate-register conflict ───────────
-- 057 body verbatim, plus the attendance branch in both
-- unique_violation handlers (marked PHASE 13c). Every entity, the
-- permission/scope checks and the grant posture are preserved.
-- Maps an attendance unique_violation on ux_attendance_live_timing to
-- a structured already_exists conflict carrying the EXISTING register
-- row (same tenant/student/date/timing, different id). Returns NULL
-- when no such row exists (caller re-raises). p_effective is the
-- payload (INSERT) or existing-row||payload (UPDATE); a missing
-- timing_id means the tenant default, matching the fill trigger.
CREATE OR REPLACE FUNCTION public.attendance_unique_violation_conflict(
  p_tenant     UUID,
  p_effective  JSONB,
  p_exclude_id UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_student UUID;
  v_date    DATE;
  v_timing  UUID;
  v_row     JSONB;
  v_rev     INT;
BEGIN
  BEGIN
    v_student := NULLIF(p_effective->>'student_id', '')::UUID;
    v_date    := NULLIF(p_effective->>'date', '')::DATE;
    v_timing  := NULLIF(p_effective->>'timing_id', '')::UUID;
  EXCEPTION WHEN OTHERS THEN
    RETURN NULL;
  END;
  IF v_student IS NULL OR v_date IS NULL THEN
    RETURN NULL;
  END IF;
  IF v_timing IS NULL THEN
    SELECT id INTO v_timing
      FROM public.attendance_timings
     WHERE tenant_id = p_tenant AND is_default
     LIMIT 1;
  END IF;
  SELECT a.revision, to_jsonb(a) INTO v_rev, v_row
    FROM public.attendance a
   WHERE a.tenant_id = p_tenant
     AND a.student_id = v_student
     AND a.date = v_date
     AND a.timing_id IS NOT DISTINCT FROM v_timing
     AND a.deleted_at IS NULL
     AND a.id <> p_exclude_id
   LIMIT 1;
  IF v_row IS NULL THEN
    RETURN NULL;
  END IF;
  RETURN jsonb_build_object(
    'ok', false,
    'reason', 'already_exists',
    'conflict_kind', 'duplicate_attendance',
    'server_revision', v_rev,
    'server_row', v_row,
    'financial', FALSE);
END;
$$;

REVOKE ALL ON FUNCTION
  public.attendance_unique_violation_conflict(UUID, JSONB, UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION
  public.attendance_unique_violation_conflict(UUID, JSONB, UUID) FROM anon;
-- No authenticated grant: only sync_apply (SECURITY DEFINER) calls it.

CREATE OR REPLACE FUNCTION public.sync_apply(
  p_entity        TEXT,
  p_entity_id     UUID,
  p_base_revision INT,
  p_payload       JSONB,
  p_op            TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_entity       TEXT;
  v_financial    BOOLEAN;
  v_id           UUID;
  v_tenant       UUID;
  v_row_tenant   UUID;
  v_cur_revision INT;
  v_deleted_at   TIMESTAMPTZ;
  v_row          JSONB;
  v_new_revision INT;
  v_sv           BIGINT;
  v_uid          UUID;
  v_found        BOOLEAN;
  v_rows         INT;
  v_cols         TEXT;
  v_sel          TEXT;
  v_ins_cols     TEXT;
  v_ins_sel      TEXT;
  v_stamp        TEXT;
  v_has_updated_by BOOLEAN;
  v_has_updated_at BOOLEAN;
  v_perm         TEXT;
  v_class_id     UUID;
  v_constraint   TEXT;
BEGIN
  v_uid := auth.uid();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'sync: unauthenticated';
  END IF;

  IF p_op NOT IN ('insert', 'update', 'delete') THEN
    RAISE EXCEPTION 'sync: unknown op %', p_op;
  END IF;

  -- ── 1) whitelist p_entity via CASE — no dynamic table names ──
  CASE p_entity
    WHEN 'darjas'               THEN v_entity := 'darjas';
    WHEN 'classes'              THEN v_entity := 'classes';
    WHEN 'students'             THEN v_entity := 'students';
    WHEN 'staff'                THEN v_entity := 'staff';
    WHEN 'attendance'           THEN v_entity := 'attendance';
    WHEN 'fees'                 THEN v_entity := 'fees';
    WHEN 'exams'                THEN v_entity := 'exams';
    WHEN 'results'              THEN v_entity := 'results';
    WHEN 'announcements'        THEN v_entity := 'announcements';
    WHEN 'darja_sections'       THEN v_entity := 'darja_sections';
    WHEN 'library_books'        THEN v_entity := 'library_books';
    WHEN 'book_issues'          THEN v_entity := 'book_issues';
    WHEN 'finance_transactions' THEN v_entity := 'finance_transactions';
    WHEN 'accounts'             THEN v_entity := 'accounts';
    WHEN 'fee_structures'       THEN v_entity := 'fee_structures';
    WHEN 'fee_items'            THEN v_entity := 'fee_items';
    WHEN 'invoices'             THEN v_entity := 'invoices';
    WHEN 'invoice_items'        THEN v_entity := 'invoice_items';
    WHEN 'payments'             THEN v_entity := 'payments';
    WHEN 'payment_allocations'  THEN v_entity := 'payment_allocations';
    WHEN 'refunds'              THEN v_entity := 'refunds';
    WHEN 'discounts'            THEN v_entity := 'discounts';
    WHEN 'scholarships'         THEN v_entity := 'scholarships';
    WHEN 'expenses'             THEN v_entity := 'expenses';
    WHEN 'income'               THEN v_entity := 'income';
    WHEN 'transactions'         THEN v_entity := 'transactions';
    ELSE RAISE EXCEPTION 'sync: unknown entity %', p_entity;
  END CASE;

  -- ── 1b) permission map — fail closed on unknown (entity, op) ──
  v_perm := public.sync_required_permission(p_entity, p_op);
  IF v_perm IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'forbidden:unknown_entity_or_op');
  END IF;

  v_financial := v_entity IN (
    'accounts','fee_structures','fee_items','invoices','invoice_items',
    'payments','payment_allocations','refunds','discounts','scholarships',
    'expenses','income','transactions'
  );

  SELECT
    EXISTS (SELECT 1 FROM information_schema.columns
             WHERE table_schema='public' AND table_name=v_entity AND column_name='updated_by'),
    EXISTS (SELECT 1 FROM information_schema.columns
             WHERE table_schema='public' AND table_name=v_entity AND column_name='updated_at')
    INTO v_has_updated_by, v_has_updated_at;


  -- ── 2) INSERT ──────────────────────────────────────────────
  IF p_op = 'insert' THEN
    v_id := COALESCE(p_entity_id, NULLIF(p_payload->>'id','')::UUID, gen_random_uuid());

    -- 033: tenant + membership FIRST, before any existence probe.
    v_tenant := NULLIF(p_payload->>'tenant_id','')::UUID;
    IF v_tenant IS NULL THEN
      RETURN jsonb_build_object('ok', false, 'reason', 'forbidden:missing_tenant');
    END IF;
    IF NOT (public.is_platform_admin() OR public.is_tenant_member(v_tenant)) THEN
      RETURN jsonb_build_object('ok', false, 'reason', 'forbidden:not_member');
    END IF;
    IF NOT public.tenant_has_permission(v_tenant, v_perm) THEN
      RETURN jsonb_build_object('ok', false, 'reason', 'forbidden:missing_permission',
                                'permission', v_perm);
    END IF;

    IF v_entity IN ('results', 'attendance') THEN
      BEGIN
        v_class_id := NULLIF(p_payload->>'class_id','')::UUID;
      EXCEPTION WHEN OTHERS THEN
        v_class_id := NULL;
      END;
      IF NOT public.sync_scope_ok(v_tenant, v_perm, v_class_id) THEN
        RETURN jsonb_build_object('ok', false, 'reason', 'forbidden:scope');
      END IF;
    END IF;

    EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I WHERE id = $1)', v_entity)
      INTO v_found USING v_id;
    IF v_found THEN
      -- 033: only reveal the row when it belongs to the caller's tenant
      -- (or the caller is a platform admin). Cross-tenant UUID probes
      -- get a bare reason — no data.
      EXECUTE format(
        'SELECT t.tenant_id, t.revision, ' ||
        'CASE WHEN $2 OR t.tenant_id = $3 THEN to_jsonb(t) END ' ||
        'FROM public.%I t WHERE t.id = $1', v_entity)
        INTO v_row_tenant, v_cur_revision, v_row
        USING v_id, public.is_platform_admin(), v_tenant;
      RETURN jsonb_build_object('ok', false, 'reason', 'already_exists',
                                'server_revision', v_cur_revision,
                                'server_row', v_row,
                                'financial', v_financial);
    END IF;

    SELECT
      string_agg(quote_ident(c.column_name), ', ' ORDER BY c.ordinal_position),
      string_agg('p.' || quote_ident(c.column_name), ', ' ORDER BY c.ordinal_position)
      INTO v_ins_cols, v_ins_sel
      FROM information_schema.columns c
     WHERE c.table_schema = 'public'
       AND c.table_name   = v_entity
       AND c.is_generated = 'NEVER'
       AND c.column_name NOT IN
             ('id','revision','server_version','updated_by','deleted_at')
       AND p_payload ? c.column_name;

    IF v_ins_cols IS NULL THEN
      RAISE EXCEPTION 'sync: insert payload carries no writable columns';
    END IF;

    -- 057 (REG-P2-054): a students unique_violation (052 indexes)
    -- must SURFACE as a parked conflict, not raise: the transport
    -- maps a raised PostgREST error to null (transport failure), so
    -- the op would burn retries forever and never reach the review
    -- UI. Other entities keep the old raise behaviour.
    BEGIN
      EXECUTE format(
        'INSERT INTO public.%I (id, %s, revision, updated_by) ' ||
        'SELECT $2, %s, 1, $3 ' ||
        'FROM jsonb_populate_record(NULL::public.%I, $1) AS p ' ||
        'RETURNING revision',
        v_entity, v_ins_cols, v_ins_sel, v_entity)
        INTO v_new_revision
        USING p_payload, v_id, v_uid;
    EXCEPTION WHEN unique_violation THEN
      GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
      IF v_entity = 'students' THEN
        RETURN public.student_unique_violation_conflict(
          v_tenant, p_payload, v_constraint);
      END IF;
      -- PHASE 13c: another device already created this student's
      -- register row for (date, timing) under a different id. Surface
      -- it as already_exists with the server row so the client merges
      -- the two marks deterministically instead of dead-lettering.
      IF v_entity = 'attendance' THEN
        v_row := public.attendance_unique_violation_conflict(
          v_tenant, p_payload, v_id);
        IF v_row IS NOT NULL THEN
          RETURN v_row;
        END IF;
      END IF;
      RAISE;
    END;

    RETURN jsonb_build_object('ok', true, 'new_revision', v_new_revision, 'id', v_id);
  END IF;


  -- ── update / delete share the fetch + guards ────────────────
  IF p_base_revision IS NULL THEN
    RAISE EXCEPTION 'sync: base_revision is required for %', p_op;
  END IF;

  EXECUTE format(
    'SELECT t.revision, t.tenant_id, t.deleted_at, to_jsonb(t) ' ||
    'FROM public.%I t WHERE t.id = $1', v_entity)
    INTO v_cur_revision, v_tenant, v_deleted_at, v_row
    USING p_entity_id;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows = 0 THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_found');
  END IF;

  -- 033: tenant_id comes from the EXISTING row; rows outside the
  -- caller's access return 'not_found' (closes the exists-vs-forbidden
  -- oracle; previously this raised a distinguishing exception).
  IF NOT (public.is_platform_admin() OR public.is_tenant_member(v_tenant)) THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_found');
  END IF;

  IF NOT public.tenant_has_permission(v_tenant, v_perm) THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'forbidden:missing_permission',
                              'permission', v_perm);
  END IF;

  IF v_entity IN ('results', 'attendance') THEN
    BEGIN
      v_class_id := NULLIF(v_row->>'class_id','')::UUID;
    EXCEPTION WHEN OTHERS THEN
      v_class_id := NULL;
    END;
    IF v_class_id IS NULL THEN
      BEGIN
        v_class_id := NULLIF(p_payload->>'class_id','')::UUID;
      EXCEPTION WHEN OTHERS THEN
        v_class_id := NULL;
      END;
    END IF;
    IF NOT public.sync_scope_ok(v_tenant, v_perm, v_class_id) THEN
      RETURN jsonb_build_object('ok', false, 'reason', 'forbidden:scope');
    END IF;
  END IF;

  IF v_deleted_at IS NOT NULL THEN
    IF p_op = 'delete' THEN
      RETURN jsonb_build_object('ok', false, 'reason', 'already_deleted',
                                'server_revision', v_cur_revision,
                                'server_row', v_row,
                                'financial', v_financial);
    END IF;
    RETURN jsonb_build_object('ok', false, 'reason', 'deleted',
                              'server_revision', v_cur_revision,
                              'server_row', v_row,
                              'financial', v_financial);
  END IF;

  -- Pre-check (fast path); the write itself is predicated on the
  -- revision below, which is the atomic guarantee.
  IF v_cur_revision IS DISTINCT FROM p_base_revision THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'conflict',
                              'server_revision', v_cur_revision,
                              'server_row', v_row,
                              'financial', v_financial);
  END IF;

  v_stamp := '';
  IF v_has_updated_by THEN v_stamp := v_stamp || ', updated_by = $3'; END IF;
  IF v_has_updated_at THEN v_stamp := v_stamp || ', updated_at = now()'; END IF;
  v_stamp := v_stamp || ', server_version = $4';


  -- ── 3) UPDATE ──────────────────────────────────────────────
  -- 033: atomic — the revision predicate is part of the UPDATE.
  IF p_op = 'update' THEN
    SELECT
      string_agg(quote_ident(c.column_name), ', ' ORDER BY c.ordinal_position),
      string_agg('p.' || quote_ident(c.column_name), ', ' ORDER BY c.ordinal_position)
      INTO v_cols, v_sel
      FROM information_schema.columns c
     WHERE c.table_schema = 'public'
       AND c.table_name   = v_entity
       AND c.is_generated = 'NEVER'
       AND c.column_name NOT IN
             ('id','tenant_id','revision','server_version',
              'updated_by','deleted_at','created_at','updated_at')
       AND p_payload ? c.column_name;

    IF v_cols IS NULL THEN
      RETURN jsonb_build_object('ok', true, 'new_revision', v_cur_revision);
    END IF;

    v_sv := nextval('public.sync_server_version_seq');
    -- 057 (REG-P2-054): same surfacing as the INSERT branch — renaming
    -- a student onto a taken roll_no / identity is the same
    -- invisible-retry bug. The lookup merges the payload over the
    -- existing row (v_row || p_payload) for the effective new values.
    BEGIN
      EXECUTE format(
        'UPDATE public.%I t SET (%s) = ' ||
        '(SELECT %s FROM jsonb_populate_record(NULL::public.%I, $1) AS p)' ||
        '%s WHERE t.id = $2 AND t.revision = $5 RETURNING t.revision',
        v_entity, v_cols, v_sel, v_entity, v_stamp)
        INTO v_new_revision
        USING p_payload, p_entity_id, v_uid, v_sv, p_base_revision;
    EXCEPTION WHEN unique_violation THEN
      GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
      IF v_entity = 'students' THEN
        RETURN public.student_unique_violation_conflict(
          v_tenant, v_row || p_payload, v_constraint);
      END IF;
      -- PHASE 13c: same duplicate-register surfacing as INSERT; the
      -- effective values merge the payload over the existing row.
      IF v_entity = 'attendance' THEN
        v_row := public.attendance_unique_violation_conflict(
          v_tenant, v_row || p_payload, p_entity_id);
        IF v_row IS NOT NULL THEN
          RETURN v_row;
        END IF;
      END IF;
      RAISE;
    END;
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    IF v_rows = 0 THEN
      -- Lost the race between the pre-check and the write: re-read and
      -- report a conflict with fresh server state.
      EXECUTE format(
        'SELECT t.revision, to_jsonb(t) FROM public.%I t WHERE t.id = $1', v_entity)
        INTO v_cur_revision, v_row
        USING p_entity_id;
      RETURN jsonb_build_object('ok', false, 'reason', 'conflict',
                                'server_revision', v_cur_revision,
                                'server_row', v_row,
                                'financial', v_financial);
    END IF;

    RETURN jsonb_build_object('ok', true, 'new_revision', v_new_revision);
  END IF;


  -- ── 4) DELETE (soft) ───────────────────────────────────────
  -- 033: atomic — predicated on the revision like UPDATE.
  v_stamp := '';
  IF v_has_updated_by THEN v_stamp := v_stamp || ', updated_by = $2'; END IF;
  IF v_has_updated_at THEN v_stamp := v_stamp || ', updated_at = now()'; END IF;
  v_stamp := v_stamp || ', server_version = $3';

  v_sv := nextval('public.sync_server_version_seq');
  EXECUTE format(
    'UPDATE public.%I t SET deleted_at = now()%s ' ||
    'WHERE t.id = $1 AND t.revision = $4 RETURNING t.revision',
    v_entity, v_stamp)
    INTO v_new_revision
    USING p_entity_id, v_uid, v_sv, p_base_revision;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows = 0 THEN
    EXECUTE format(
      'SELECT t.revision, to_jsonb(t) FROM public.%I t WHERE t.id = $1', v_entity)
      INTO v_cur_revision, v_row
      USING p_entity_id;
    RETURN jsonb_build_object('ok', false, 'reason', 'conflict',
                              'server_revision', v_cur_revision,
                              'server_row', v_row,
                              'financial', v_financial);
  END IF;

  RETURN jsonb_build_object('ok', true, 'new_revision', v_new_revision);
END;
$$;

COMMENT ON FUNCTION public.sync_apply(TEXT, UUID, INT, JSONB, TEXT) IS
  '068 (base 057): 057 body verbatim + attendance duplicate-register '
  'surfacing: an attendance INSERT/UPDATE violating '
  'ux_attendance_live_timing (tenant, student, date, timing) returns '
  '{ok:false, reason:''already_exists'', conflict_kind: '
  'duplicate_attendance, server_row} via '
  'attendance_unique_violation_conflict instead of raising, so the '
  'client merges the two marks deterministically. timing_id flows '
  'through the dynamic column list; the composite FK '
  '(timing_id, tenant_id) blocks cross-tenant timing ids.';

-- Pin sync_apply grants (CREATE OR REPLACE preserves them; restated
-- so the posture is explicit — 065/066 oracle grants untouched).
REVOKE ALL ON FUNCTION
  public.sync_apply(TEXT, UUID, INT, JSONB, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION
  public.sync_apply(TEXT, UUID, INT, JSONB, TEXT) FROM anon;
GRANT EXECUTE ON FUNCTION
  public.sync_apply(TEXT, UUID, INT, JSONB, TEXT) TO authenticated, service_role;


-- ── 9. Ledger stamp ─────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version)
VALUES ('068_attendance_timings_calendar')
ON CONFLICT DO NOTHING;

