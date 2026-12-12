-- ═══════════════════════════════════════════════════════════════════
-- 067_hifz_namaz_tarbiyat.sql — Phase 13a: daily-record modules
-- Hifz/Nazira/Qaidah, Namaz tracker, Tarbiyat chart.
--
-- Four new tables, all tenant-scoped daily records with a
-- UNIQUE(tenant_id, student_id, record_date) upsert key (one record
-- per student per day; the app upserts, so retries are idempotent):
--
--   hifz_daily_records      sabaq / sabqi / manzil per day
--   student_hifz_progress   30-para tracker state per student
--   namaz_daily_records     five prayers + sunnah/nawafil per day
--   tarbiyat_daily_records  akhlaq / aadab / routine (1..5) per day
--
-- RLS mirrors the attendance policies (007_tenant_rls.sql) exactly:
-- tenant identity/authority comes from the trusted auth context via
-- is_tenant_member() + tenant_has_permission() (both auth.uid()-bound;
-- see 049/065/066 for the grant posture — this migration does not
-- touch any function grants). A client-supplied tenant_id alone
-- grants nothing. Parents may SELECT their own child's rows via
-- students.parent_user_id, same as attendance/fees.
--
-- No DELETE policy and no DELETE grant: there is no *.delete code
-- for these modules (default deny). Corrections happen by upserting
-- the same day's record; removing a record entirely is deliberately
-- not possible from the client in this phase.
--
-- Permission codes (seeded with the 019 label columns — label_urdu
-- is NOT NULL, omitting it broke the first live 054 run):
--   hifz.view / hifz.record, namaz.view / namaz.record,
--   tarbiyat.view / tarbiyat.record
--
-- Grants mirror the attendance equivalents (005 + 019):
--   * all six codes: tenant_owner, tenant_admin, mohtamim,
--     naib_mohtamim ("all tenant codes" pattern), nazim_aala
--     (holds attendance.*).
--   * the three .view codes: teacher, ustad, ustad_hifz, staff,
--     principal, nazim_taleem, nazim_hifz, nazim_darul_iqama,
--     warden, hr_incharge (the attendance.view holders).
--   * the three .record codes: teacher, ustad, ustad_hifz, staff,
--     warden (the attendance.mark holders), plus nazim_hifz gets
--     hifz.record (head of the hifz department must be able to
--     record/correct) and students.view (his template lacked it, so
--     he could not read the roster his own screens list — the
--     students SELECT policy gates on students.view).
-- Tenant admins can narrow any of this per tenant in the role editor.
--
-- Existing tenants: tenant_has_permission resolves through
-- tenant_roles/tenant_role_permissions (020), so the global grant
-- alone would leave existing tenants without the codes. The
-- per-tenant backfill below copies each code into every existing
-- tenant role whose template holds it (054 pattern). Safe w.r.t.
-- 019's "never re-add a deliberately removed permission" rule: the
-- codes never existed, so no tenant could have removed them. New
-- tenants get them via provision_role_templates (021), which copies
-- from the global catalog at provisioning time.
--
-- Idempotent: CREATE TABLE IF NOT EXISTS, DROP POLICY/TRIGGER IF
-- EXISTS + CREATE, ON CONFLICT DO NOTHING throughout. Safe to re-run.
-- ═══════════════════════════════════════════════════════════════════

-- ── tables ───────────────────────────────────────────────────────

CREATE TABLE IF NOT EXISTS public.hifz_daily_records (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  student_id      UUID NOT NULL REFERENCES public.students(id) ON DELETE CASCADE,
  record_date     DATE NOT NULL,
  track           TEXT NOT NULL CHECK (track IN ('hifz', 'nazira', 'qaidah')),
  sabaq_para      SMALLINT CHECK (sabaq_para BETWEEN 1 AND 30),
  sabaq_surah     SMALLINT CHECK (sabaq_surah BETWEEN 1 AND 114),
  sabaq_from_ayah SMALLINT CHECK (sabaq_from_ayah >= 1),
  sabaq_to_ayah   SMALLINT CHECK (sabaq_to_ayah >= 1),
  sabaq_mistakes  SMALLINT CHECK (sabaq_mistakes >= 0),
  sabaq_grade     TEXT CHECK (sabaq_grade IN ('excellent', 'good', 'fair', 'weak')),
  sabqi_para      SMALLINT CHECK (sabqi_para BETWEEN 1 AND 30),
  sabqi_mistakes  SMALLINT CHECK (sabqi_mistakes >= 0),
  sabqi_grade     TEXT CHECK (sabqi_grade IN ('excellent', 'good', 'fair', 'weak')),
  manzil_para     SMALLINT CHECK (manzil_para BETWEEN 1 AND 30),
  manzil_mistakes SMALLINT CHECK (manzil_mistakes >= 0),
  manzil_grade    TEXT CHECK (manzil_grade IN ('excellent', 'good', 'fair', 'weak')),
  listener_name   TEXT,
  notes           TEXT,
  recorded_by     UUID,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT ux_hifz_daily_records_day UNIQUE (tenant_id, student_id, record_date)
);

CREATE TABLE IF NOT EXISTS public.student_hifz_progress (
  tenant_id       UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  student_id      UUID NOT NULL REFERENCES public.students(id) ON DELETE CASCADE,
  track           TEXT NOT NULL DEFAULT 'hifz'
                    CHECK (track IN ('hifz', 'nazira', 'qaidah')),
  current_para    SMALLINT CHECK (current_para BETWEEN 1 AND 30),
  completed_paras SMALLINT NOT NULL DEFAULT 0
                    CHECK (completed_paras BETWEEN 0 AND 30),
  started_on      DATE,
  target_date     DATE,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, student_id)
);

CREATE TABLE IF NOT EXISTS public.namaz_daily_records (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id    UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  student_id   UUID NOT NULL REFERENCES public.students(id) ON DELETE CASCADE,
  record_date  DATE NOT NULL,
  fajr         TEXT CHECK (fajr    IN ('masjid', 'home', 'qada', 'missed')),
  dhuhr        TEXT CHECK (dhuhr   IN ('masjid', 'home', 'qada', 'missed')),
  asr          TEXT CHECK (asr     IN ('masjid', 'home', 'qada', 'missed')),
  maghrib      TEXT CHECK (maghrib IN ('masjid', 'home', 'qada', 'missed')),
  isha         TEXT CHECK (isha    IN ('masjid', 'home', 'qada', 'missed')),
  sunnah_done  BOOLEAN,
  nawafil_done BOOLEAN,
  notes        TEXT,
  recorded_by  UUID,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT ux_namaz_daily_records_day UNIQUE (tenant_id, student_id, record_date)
);

CREATE TABLE IF NOT EXISTS public.tarbiyat_daily_records (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  student_id  UUID NOT NULL REFERENCES public.students(id) ON DELETE CASCADE,
  record_date DATE NOT NULL,
  akhlaq      SMALLINT CHECK (akhlaq  BETWEEN 1 AND 5),
  aadab       SMALLINT CHECK (aadab   BETWEEN 1 AND 5),
  routine     SMALLINT CHECK (routine BETWEEN 1 AND 5),
  activities  TEXT,
  goal        TEXT,
  notes       TEXT,
  recorded_by UUID,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT ux_tarbiyat_daily_records_day UNIQUE (tenant_id, student_id, record_date)
);

CREATE INDEX IF NOT EXISTS idx_hifz_daily_tenant_date
  ON public.hifz_daily_records (tenant_id, record_date);
CREATE INDEX IF NOT EXISTS idx_hifz_daily_student_date
  ON public.hifz_daily_records (tenant_id, student_id, record_date);
CREATE INDEX IF NOT EXISTS idx_namaz_daily_tenant_date
  ON public.namaz_daily_records (tenant_id, record_date);
CREATE INDEX IF NOT EXISTS idx_namaz_daily_student_date
  ON public.namaz_daily_records (tenant_id, student_id, record_date);
CREATE INDEX IF NOT EXISTS idx_tarbiyat_daily_tenant_date
  ON public.tarbiyat_daily_records (tenant_id, record_date);
CREATE INDEX IF NOT EXISTS idx_tarbiyat_daily_student_date
  ON public.tarbiyat_daily_records (tenant_id, student_id, record_date);

-- ── updated_at triggers (063 pattern: shared set_updated_at()) ───
DROP TRIGGER IF EXISTS hifz_daily_records_set_updated_at
  ON public.hifz_daily_records;
CREATE TRIGGER hifz_daily_records_set_updated_at
  BEFORE UPDATE ON public.hifz_daily_records
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS student_hifz_progress_set_updated_at
  ON public.student_hifz_progress;
CREATE TRIGGER student_hifz_progress_set_updated_at
  BEFORE UPDATE ON public.student_hifz_progress
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS namaz_daily_records_set_updated_at
  ON public.namaz_daily_records;
CREATE TRIGGER namaz_daily_records_set_updated_at
  BEFORE UPDATE ON public.namaz_daily_records
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS tarbiyat_daily_records_set_updated_at
  ON public.tarbiyat_daily_records;
CREATE TRIGGER tarbiyat_daily_records_set_updated_at
  BEFORE UPDATE ON public.tarbiyat_daily_records
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ── permission codes ─────────────────────────────────────────────
-- Seed rows (005 pattern + 019 columns in the INSERT itself).
INSERT INTO public.permissions
  (code, name, module, description, label_urdu, category_urdu, sort_order)
VALUES
  ('hifz.view',       'View Hifz Records',      'hifz',
   'Read hifz/nazira/qaidah daily records',
   'حفظ و ناظرہ دیکھنا', 'حفظ و تربیت', 1),
  ('hifz.record',     'Record Hifz',            'hifz',
   'Record sabaq/sabqi/manzil and hifz progress',
   'حفظ و ناظرہ درج کرنا', 'حفظ و تربیت', 2),
  ('namaz.view',      'View Namaz Records',     'namaz',
   'Read daily namaz records',
   'نماز کا ریکارڈ دیکھنا', 'حفظ و تربیت', 3),
  ('namaz.record',    'Record Namaz',           'namaz',
   'Record daily namaz',
   'نماز کا ریکارڈ درج کرنا', 'حفظ و تربیت', 4),
  ('tarbiyat.view',   'View Tarbiyat Records',  'tarbiyat',
   'Read daily tarbiyat records',
   'تربیت کا ریکارڈ دیکھنا', 'حفظ و تربیت', 5),
  ('tarbiyat.record', 'Record Tarbiyat',        'tarbiyat',
   'Record daily tarbiyat',
   'تربیت کا ریکارڈ درج کرنا', 'حفظ و تربیت', 6)
ON CONFLICT (code) DO NOTHING;

-- Label backfill safety net (054 pattern) for any row seeded without
-- labels by an earlier partial run.
UPDATE public.permissions SET label_urdu = 'حفظ و ناظرہ دیکھنا',
  category_urdu = 'حفظ و تربیت', sort_order = 1 WHERE code = 'hifz.view';
UPDATE public.permissions SET label_urdu = 'حفظ و ناظرہ درج کرنا',
  category_urdu = 'حفظ و تربیت', sort_order = 2 WHERE code = 'hifz.record';
UPDATE public.permissions SET label_urdu = 'نماز کا ریکارڈ دیکھنا',
  category_urdu = 'حفظ و تربیت', sort_order = 3 WHERE code = 'namaz.view';
UPDATE public.permissions SET label_urdu = 'نماز کا ریکارڈ درج کرنا',
  category_urdu = 'حفظ و تربیت', sort_order = 4 WHERE code = 'namaz.record';
UPDATE public.permissions SET label_urdu = 'تربیت کا ریکارڈ دیکھنا',
  category_urdu = 'حفظ و تربیت', sort_order = 5 WHERE code = 'tarbiyat.view';
UPDATE public.permissions SET label_urdu = 'تربیت کا ریکارڈ درج کرنا',
  category_urdu = 'حفظ و تربیت', sort_order = 6 WHERE code = 'tarbiyat.record';

-- ── global grants (mirror attendance equivalents; see header) ────
-- All six codes: "all tenant codes" roles + nazim_aala.
INSERT INTO public.role_permissions (role_id, permission_id)
SELECT r.id, p.id
  FROM public.roles r
 CROSS JOIN public.permissions p
 WHERE r.name IN ('tenant_owner', 'tenant_admin', 'mohtamim',
                  'naib_mohtamim', 'nazim_aala')
   AND p.code IN ('hifz.view', 'hifz.record', 'namaz.view',
                  'namaz.record', 'tarbiyat.view', 'tarbiyat.record')
ON CONFLICT (role_id, permission_id) DO NOTHING;

-- The three .view codes: attendance.view holders (005 + 019).
INSERT INTO public.role_permissions (role_id, permission_id)
SELECT r.id, p.id
  FROM public.roles r
 CROSS JOIN public.permissions p
 WHERE r.name IN ('teacher', 'ustad', 'ustad_hifz', 'staff',
                  'principal', 'nazim_taleem', 'nazim_hifz',
                  'nazim_darul_iqama', 'warden', 'hr_incharge')
   AND p.code IN ('hifz.view', 'namaz.view', 'tarbiyat.view')
ON CONFLICT (role_id, permission_id) DO NOTHING;

-- The three .record codes: attendance.mark holders (005 + 019).
INSERT INTO public.role_permissions (role_id, permission_id)
SELECT r.id, p.id
  FROM public.roles r
 CROSS JOIN public.permissions p
 WHERE r.name IN ('teacher', 'ustad', 'ustad_hifz', 'staff', 'warden')
   AND p.code IN ('hifz.record', 'namaz.record', 'tarbiyat.record')
ON CONFLICT (role_id, permission_id) DO NOTHING;

-- nazim_hifz: hifz.record (record/correct as department head) +
-- students.view (roster reads; his 019 template lacked it).
INSERT INTO public.role_permissions (role_id, permission_id)
SELECT r.id, p.id
  FROM public.roles r
 CROSS JOIN public.permissions p
 WHERE r.name = 'nazim_hifz'
   AND p.code IN ('hifz.record', 'students.view')
ON CONFLICT (role_id, permission_id) DO NOTHING;

-- ── per-tenant backfill (054 pattern) ────────────────────────────
-- Existing tenants resolve permissions through tenant_role_permissions,
-- so copy each new code into every existing tenant role whose template
-- holds it. students.view for nazim_hifz is included for the same
-- reason (a code his template never held, so no tenant could have
-- deliberately removed it from that role — see header).
INSERT INTO public.tenant_role_permissions (tenant_role_id, permission_id)
SELECT tr.id, p.id
  FROM public.tenant_roles tr
  JOIN public.roles r             ON r.name = tr.template_key
  JOIN public.role_permissions rp ON rp.role_id = r.id
  JOIN public.permissions p       ON p.id = rp.permission_id
 WHERE p.code IN ('hifz.view', 'hifz.record', 'namaz.view',
                  'namaz.record', 'tarbiyat.view', 'tarbiyat.record')
    OR (tr.template_key = 'nazim_hifz' AND p.code = 'students.view')
ON CONFLICT (tenant_role_id, permission_id) DO NOTHING;

-- ── RLS (attendance pattern, 007) ────────────────────────────────
ALTER TABLE public.hifz_daily_records     ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.student_hifz_progress  ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.namaz_daily_records    ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.tarbiyat_daily_records ENABLE ROW LEVEL SECURITY;

-- Table privileges: RLS does the real gating (018 pattern). No
-- DELETE grant and no DELETE policy — default deny (see header).
REVOKE ALL ON public.hifz_daily_records     FROM PUBLIC, anon;
REVOKE ALL ON public.student_hifz_progress  FROM PUBLIC, anon;
REVOKE ALL ON public.namaz_daily_records    FROM PUBLIC, anon;
REVOKE ALL ON public.tarbiyat_daily_records FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE ON public.hifz_daily_records     TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.student_hifz_progress  TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.namaz_daily_records    TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.tarbiyat_daily_records TO authenticated;

-- hifz_daily_records (hifz.*) — parents see own children's records
DROP POLICY IF EXISTS hifz_daily_select_tenant ON public.hifz_daily_records;
CREATE POLICY hifz_daily_select_tenant ON public.hifz_daily_records
  FOR SELECT USING (
    public.is_platform_admin()
    OR (
      public.is_tenant_member(hifz_daily_records.tenant_id)
      AND (
        public.tenant_has_permission(hifz_daily_records.tenant_id, 'hifz.view')
        OR hifz_daily_records.student_id IN (
          SELECT s.id FROM public.students s
          WHERE s.parent_user_id = auth.uid()
            AND s.tenant_id = hifz_daily_records.tenant_id
        )
      )
    )
  );
DROP POLICY IF EXISTS hifz_daily_insert_tenant ON public.hifz_daily_records;
CREATE POLICY hifz_daily_insert_tenant ON public.hifz_daily_records
  FOR INSERT WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(hifz_daily_records.tenant_id)
        AND public.tenant_has_permission(hifz_daily_records.tenant_id, 'hifz.record'))
  );
DROP POLICY IF EXISTS hifz_daily_update_tenant ON public.hifz_daily_records;
CREATE POLICY hifz_daily_update_tenant ON public.hifz_daily_records
  FOR UPDATE USING (
    public.is_platform_admin()
    OR (
      public.is_tenant_member(hifz_daily_records.tenant_id)
      AND (
        public.tenant_has_permission(hifz_daily_records.tenant_id, 'hifz.view')
        OR hifz_daily_records.student_id IN (
          SELECT s.id FROM public.students s
          WHERE s.parent_user_id = auth.uid()
            AND s.tenant_id = hifz_daily_records.tenant_id
        )
      )
    )
  ) WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(hifz_daily_records.tenant_id)
        AND public.tenant_has_permission(hifz_daily_records.tenant_id, 'hifz.record'))
  );

-- student_hifz_progress (hifz.*) — parents see own children's progress
DROP POLICY IF EXISTS hifz_progress_select_tenant ON public.student_hifz_progress;
CREATE POLICY hifz_progress_select_tenant ON public.student_hifz_progress
  FOR SELECT USING (
    public.is_platform_admin()
    OR (
      public.is_tenant_member(student_hifz_progress.tenant_id)
      AND (
        public.tenant_has_permission(student_hifz_progress.tenant_id, 'hifz.view')
        OR student_hifz_progress.student_id IN (
          SELECT s.id FROM public.students s
          WHERE s.parent_user_id = auth.uid()
            AND s.tenant_id = student_hifz_progress.tenant_id
        )
      )
    )
  );
DROP POLICY IF EXISTS hifz_progress_insert_tenant ON public.student_hifz_progress;
CREATE POLICY hifz_progress_insert_tenant ON public.student_hifz_progress
  FOR INSERT WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(student_hifz_progress.tenant_id)
        AND public.tenant_has_permission(student_hifz_progress.tenant_id, 'hifz.record'))
  );
DROP POLICY IF EXISTS hifz_progress_update_tenant ON public.student_hifz_progress;
CREATE POLICY hifz_progress_update_tenant ON public.student_hifz_progress
  FOR UPDATE USING (
    public.is_platform_admin()
    OR (
      public.is_tenant_member(student_hifz_progress.tenant_id)
      AND (
        public.tenant_has_permission(student_hifz_progress.tenant_id, 'hifz.view')
        OR student_hifz_progress.student_id IN (
          SELECT s.id FROM public.students s
          WHERE s.parent_user_id = auth.uid()
            AND s.tenant_id = student_hifz_progress.tenant_id
        )
      )
    )
  ) WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(student_hifz_progress.tenant_id)
        AND public.tenant_has_permission(student_hifz_progress.tenant_id, 'hifz.record'))
  );

-- namaz_daily_records (namaz.*) — parents see own children's records
DROP POLICY IF EXISTS namaz_daily_select_tenant ON public.namaz_daily_records;
CREATE POLICY namaz_daily_select_tenant ON public.namaz_daily_records
  FOR SELECT USING (
    public.is_platform_admin()
    OR (
      public.is_tenant_member(namaz_daily_records.tenant_id)
      AND (
        public.tenant_has_permission(namaz_daily_records.tenant_id, 'namaz.view')
        OR namaz_daily_records.student_id IN (
          SELECT s.id FROM public.students s
          WHERE s.parent_user_id = auth.uid()
            AND s.tenant_id = namaz_daily_records.tenant_id
        )
      )
    )
  );
DROP POLICY IF EXISTS namaz_daily_insert_tenant ON public.namaz_daily_records;
CREATE POLICY namaz_daily_insert_tenant ON public.namaz_daily_records
  FOR INSERT WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(namaz_daily_records.tenant_id)
        AND public.tenant_has_permission(namaz_daily_records.tenant_id, 'namaz.record'))
  );
DROP POLICY IF EXISTS namaz_daily_update_tenant ON public.namaz_daily_records;
CREATE POLICY namaz_daily_update_tenant ON public.namaz_daily_records
  FOR UPDATE USING (
    public.is_platform_admin()
    OR (
      public.is_tenant_member(namaz_daily_records.tenant_id)
      AND (
        public.tenant_has_permission(namaz_daily_records.tenant_id, 'namaz.view')
        OR namaz_daily_records.student_id IN (
          SELECT s.id FROM public.students s
          WHERE s.parent_user_id = auth.uid()
            AND s.tenant_id = namaz_daily_records.tenant_id
        )
      )
    )
  ) WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(namaz_daily_records.tenant_id)
        AND public.tenant_has_permission(namaz_daily_records.tenant_id, 'namaz.record'))
  );

-- tarbiyat_daily_records (tarbiyat.*) — parents see own children's records
DROP POLICY IF EXISTS tarbiyat_daily_select_tenant ON public.tarbiyat_daily_records;
CREATE POLICY tarbiyat_daily_select_tenant ON public.tarbiyat_daily_records
  FOR SELECT USING (
    public.is_platform_admin()
    OR (
      public.is_tenant_member(tarbiyat_daily_records.tenant_id)
      AND (
        public.tenant_has_permission(tarbiyat_daily_records.tenant_id, 'tarbiyat.view')
        OR tarbiyat_daily_records.student_id IN (
          SELECT s.id FROM public.students s
          WHERE s.parent_user_id = auth.uid()
            AND s.tenant_id = tarbiyat_daily_records.tenant_id
        )
      )
    )
  );
DROP POLICY IF EXISTS tarbiyat_daily_insert_tenant ON public.tarbiyat_daily_records;
CREATE POLICY tarbiyat_daily_insert_tenant ON public.tarbiyat_daily_records
  FOR INSERT WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(tarbiyat_daily_records.tenant_id)
        AND public.tenant_has_permission(tarbiyat_daily_records.tenant_id, 'tarbiyat.record'))
  );
DROP POLICY IF EXISTS tarbiyat_daily_update_tenant ON public.tarbiyat_daily_records;
CREATE POLICY tarbiyat_daily_update_tenant ON public.tarbiyat_daily_records
  FOR UPDATE USING (
    public.is_platform_admin()
    OR (
      public.is_tenant_member(tarbiyat_daily_records.tenant_id)
      AND (
        public.tenant_has_permission(tarbiyat_daily_records.tenant_id, 'tarbiyat.view')
        OR tarbiyat_daily_records.student_id IN (
          SELECT s.id FROM public.students s
          WHERE s.parent_user_id = auth.uid()
            AND s.tenant_id = tarbiyat_daily_records.tenant_id
        )
      )
    )
  ) WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(tarbiyat_daily_records.tenant_id)
        AND public.tenant_has_permission(tarbiyat_daily_records.tenant_id, 'tarbiyat.record'))
  );

-- ── ledger ───────────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version)
VALUES ('067_hifz_namaz_tarbiyat')
ON CONFLICT DO NOTHING;
