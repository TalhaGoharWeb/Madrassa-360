-- ════════════════════════════════════════════════════════════════════
-- 069_parent_portal_rls.sql
-- Phase 14a: full parent portal — align own-child SELECT policies
-- with the enforced guardian link (public.student_guardians, 015).
--
-- The problem this fixes
--   The portal links children through student_guardians, but every
--   own-child SELECT policy written so far (students / attendance /
--   fees / results in 007, results again in 058, hifz / namaz /
--   tarbiyat in 067) recognises only the legacy
--   students.parent_user_id column. A guardian linked ONLY through
--   student_guardians (the link 015 declares enforced, and the one
--   the app queries) therefore sees NOTHING — fail-closed, but the
--   portal is empty for exactly the parents it was built for.
--   invoices / payments (014) have no parent clause at all, so a
--   parent can never read a receipt. attendance_timings /
--   academic_holidays / tenant_calendar_settings (068) require
--   attendance.view, which the parent role does not hold, so timing
--   names and holidays are invisible to parents.
--
-- What this does (SELECT policies only — no parent writes anywhere)
--   * public.is_guardian_of(tenant_id, student_id): SECURITY
--     DEFINER, auth.uid()-bound (same shape as is_tenant_member /
--     tenant_has_permission), TRUE when a student_guardians row
--     links the caller to that student in that tenant OR the legacy
--     students.parent_user_id matches (fallback kept). EXECUTE is
--     granted to authenticated — policies invoke it as the caller,
--     and 065/066 proved a revoked EXECUTE locks every non-admin
--     out with 42501. It takes an arbitrary student id but is
--     self-bound: it can only ever answer about the CALLER's own
--     linkage, so it is not an oracle for other users.
--   * Replaces the SELECT policy (same name) on students,
--     attendance, fees, results, hifz_daily_records,
--     student_hifz_progress, namaz_daily_records,
--     tarbiyat_daily_records: permission holder OR guardian of the
--     row's student. The results policy keeps the 058 publish gate
--     verbatim (parents/viewers see published/locked exams only).
--   * invoices SELECT: fees.view OR (guardian AND status in
--     issued/partially_paid/paid/overdue) — drafts and
--     cancelled/void invoices stay staff-only.
--   * payments SELECT: fees.view OR (guardian AND status='posted')
--     — draft/void receipts stay staff-only.
--   * attendance_timings / academic_holidays /
--     tenant_calendar_settings SELECT: any tenant member (aligns
--     with darjas / classes / exams, which are already
--     member-readable; timing names and holidays are not sensitive).
--     Writes keep their 068 gates untouched.
--   * announcements unchanged: already member-readable when active
--     (007); target filtering stays client-side.
--
-- Idempotent: CREATE OR REPLACE FUNCTION, DROP POLICY IF EXISTS +
-- CREATE POLICY, ledger stamp ON CONFLICT DO NOTHING.
-- ════════════════════════════════════════════════════════════════════

-- ── guardian-link helper ────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.is_guardian_of(
  p_tenant_id UUID,
  p_student_id UUID
)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT auth.uid() IS NOT NULL
     AND p_student_id IS NOT NULL
     AND (
       EXISTS (
         SELECT 1 FROM public.student_guardians g
         WHERE g.tenant_id = p_tenant_id
           AND g.student_id = p_student_id
           AND g.guardian_user_id = auth.uid()
       )
       OR EXISTS (
         SELECT 1 FROM public.students s
         WHERE s.id = p_student_id
           AND s.tenant_id = p_tenant_id
           AND s.parent_user_id = auth.uid()
       )
     );
$$;

REVOKE ALL ON FUNCTION public.is_guardian_of(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_guardian_of(UUID, UUID) TO authenticated;

COMMENT ON FUNCTION public.is_guardian_of(UUID, UUID) IS
  '069 (Phase 14a): TRUE when the CALLER is linked to the student in '
  'the tenant via student_guardians (015, enforced link) or the '
  'legacy students.parent_user_id fallback. auth.uid()-bound; used '
  'by own-child SELECT policies. EXECUTE granted to authenticated '
  '(policies run as the caller — see 065/066).';

-- ── students ────────────────────────────────────────────────────────
DROP POLICY IF EXISTS "students_select_tenant" ON public.students;
CREATE POLICY "students_select_tenant" ON public.students FOR SELECT USING (
  public.is_platform_admin()
  OR (
    public.is_tenant_member(students.tenant_id)
    AND (
      public.tenant_has_permission(students.tenant_id, 'students.view')
      OR public.is_guardian_of(students.tenant_id, students.id)
    )
  )
);

-- ── attendance ──────────────────────────────────────────────────────
DROP POLICY IF EXISTS "attendance_select_tenant" ON public.attendance;
CREATE POLICY "attendance_select_tenant" ON public.attendance FOR SELECT USING (
  public.is_platform_admin()
  OR (
    public.is_tenant_member(attendance.tenant_id)
    AND (
      public.tenant_has_permission(attendance.tenant_id, 'attendance.view')
      OR public.is_guardian_of(attendance.tenant_id, attendance.student_id)
    )
  )
);

-- ── fees ────────────────────────────────────────────────────────────
DROP POLICY IF EXISTS "fees_select_tenant" ON public.fees;
CREATE POLICY "fees_select_tenant" ON public.fees FOR SELECT USING (
  public.is_platform_admin()
  OR (
    public.is_tenant_member(fees.tenant_id)
    AND (
      public.tenant_has_permission(fees.tenant_id, 'fees.view')
      OR public.is_guardian_of(fees.tenant_id, fees.student_id)
    )
  )
);

-- ── results (058 publish gate kept verbatim) ────────────────────────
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
          OR public.is_guardian_of(results.tenant_id, results.student_id)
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

-- ── hifz / namaz / tarbiyat (067 tables) ────────────────────────────
DROP POLICY IF EXISTS hifz_daily_select_tenant ON public.hifz_daily_records;
CREATE POLICY hifz_daily_select_tenant ON public.hifz_daily_records
  FOR SELECT USING (
    public.is_platform_admin()
    OR (
      public.is_tenant_member(hifz_daily_records.tenant_id)
      AND (
        public.tenant_has_permission(hifz_daily_records.tenant_id, 'hifz.view')
        OR public.is_guardian_of(
             hifz_daily_records.tenant_id, hifz_daily_records.student_id)
      )
    )
  );

DROP POLICY IF EXISTS hifz_progress_select_tenant ON public.student_hifz_progress;
CREATE POLICY hifz_progress_select_tenant ON public.student_hifz_progress
  FOR SELECT USING (
    public.is_platform_admin()
    OR (
      public.is_tenant_member(student_hifz_progress.tenant_id)
      AND (
        public.tenant_has_permission(student_hifz_progress.tenant_id, 'hifz.view')
        OR public.is_guardian_of(
             student_hifz_progress.tenant_id, student_hifz_progress.student_id)
      )
    )
  );

DROP POLICY IF EXISTS namaz_daily_select_tenant ON public.namaz_daily_records;
CREATE POLICY namaz_daily_select_tenant ON public.namaz_daily_records
  FOR SELECT USING (
    public.is_platform_admin()
    OR (
      public.is_tenant_member(namaz_daily_records.tenant_id)
      AND (
        public.tenant_has_permission(namaz_daily_records.tenant_id, 'namaz.view')
        OR public.is_guardian_of(
             namaz_daily_records.tenant_id, namaz_daily_records.student_id)
      )
    )
  );

DROP POLICY IF EXISTS tarbiyat_daily_select_tenant ON public.tarbiyat_daily_records;
CREATE POLICY tarbiyat_daily_select_tenant ON public.tarbiyat_daily_records
  FOR SELECT USING (
    public.is_platform_admin()
    OR (
      public.is_tenant_member(tarbiyat_daily_records.tenant_id)
      AND (
        public.tenant_has_permission(tarbiyat_daily_records.tenant_id, 'tarbiyat.view')
        OR public.is_guardian_of(
             tarbiyat_daily_records.tenant_id, tarbiyat_daily_records.student_id)
      )
    )
  );

-- ── invoices / payments: first parent clause (014 had none) ─────────
DROP POLICY IF EXISTS "invoices_select_tenant" ON public.invoices;
CREATE POLICY "invoices_select_tenant" ON public.invoices FOR SELECT USING (
  public.is_platform_admin()
  OR (
    public.is_tenant_member(invoices.tenant_id)
    AND (
      public.tenant_has_permission(invoices.tenant_id, 'fees.view')
      OR (
        invoices.status IN ('issued', 'partially_paid', 'paid', 'overdue')
        AND public.is_guardian_of(invoices.tenant_id, invoices.student_id)
      )
    )
  )
);

DROP POLICY IF EXISTS "payments_select_tenant" ON public.payments;
CREATE POLICY "payments_select_tenant" ON public.payments FOR SELECT USING (
  public.is_platform_admin()
  OR (
    public.is_tenant_member(payments.tenant_id)
    AND (
      public.tenant_has_permission(payments.tenant_id, 'fees.view')
      OR (
        payments.status = 'posted'
        AND public.is_guardian_of(payments.tenant_id, payments.student_id)
      )
    )
  )
);

-- ── calendar reference data: member-readable (068 write gates kept) ─
DROP POLICY IF EXISTS attendance_timings_select ON public.attendance_timings;
CREATE POLICY attendance_timings_select ON public.attendance_timings
  FOR SELECT TO authenticated
  USING (
    public.is_platform_admin()
    OR public.is_tenant_member(tenant_id)
  );

DROP POLICY IF EXISTS academic_holidays_select ON public.academic_holidays;
CREATE POLICY academic_holidays_select ON public.academic_holidays
  FOR SELECT TO authenticated
  USING (
    public.is_platform_admin()
    OR public.is_tenant_member(tenant_id)
  );

DROP POLICY IF EXISTS tenant_calendar_settings_select
  ON public.tenant_calendar_settings;
CREATE POLICY tenant_calendar_settings_select
  ON public.tenant_calendar_settings
  FOR SELECT TO authenticated
  USING (
    public.is_platform_admin()
    OR public.is_tenant_member(tenant_id)
  );

-- ── ledger ──────────────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version)
VALUES ('069_parent_portal_rls')
ON CONFLICT DO NOTHING;
