-- ═══════════════════════════════════════════════════════════════
-- Madrasa-360 SaaS — Migration 083: Wave C security/database
-- (deep audit 2026-12-13, Area 1 Mediums SEC-M1..M4, M7..M11,
--  M13..M16; M10/M17/M18 are Edge Function changes, M15 re-assert)
--
-- SEC-M1 (MFA client-gate only) + SEC-M2 (forced password change
-- client-only/self-clearable): both are enforced at the three
-- central authz helpers every RLS policy / RPC already funnels
-- through — is_platform_admin(), is_tenant_member(),
-- tenant_has_permission() — instead of rewriting ~78 policies:
--   * session_aal_satisfied(): true when the session is aal2, or
--     when the user has NO verified MFA factor (non-MFA users are
--     completely unaffected — no lockout). A stolen password
--     (aal1 session, verified factor exists) now gets FALSE from
--     all three helpers, so tenant/platform data is denied at the
--     API, not just hidden by the app gate. Factor verification
--     itself goes through the Auth API, never these helpers, so
--     the legitimate user can always complete the challenge.
--   * caller_must_change_password(tenant): a membership flagged
--     must_change_password (059) confers NO member/permission
--     access in that tenant until the flag clears. The change-
--     password flow needs only the Auth API + the clear RPC
--     (neither uses these helpers), so there is no lockout trap.
--     clear_must_change_password() is hardened below: it only
--     clears when auth.users.updated_at is AFTER the flag was
--     set (password actually changed since), so calling the RPC
--     alone no longer self-clears. Admin password resets re-flag
--     via manage-users (Edge change in this wave).
--   Edge Functions run as service_role and bypass RLS, so the
--   same aal + must-change checks are mirrored in
--   supabase/functions/_shared/guard.ts (this wave).
--
-- SEC-M15 (is_tenant_admin ignores suspension): NOT reproduced
-- in the chain — 049 already redefined user_is_tenant_admin()
-- with tenant_is_active() on the membership branch, and
-- is_tenant_admin() (020) delegates to it. The platform-admin
-- branch intentionally stays suspension-exempt (platform must
-- manage suspended tenants). Re-asserted verbatim below so the
-- posture is explicit and regression-proof; the only change is
-- that the platform branch now also requires aal (SEC-M1).
--
-- 065/066 posture preserved: user_effective_permission /
-- user_code_denied / user_is_tenant_admin stay revoked from
-- authenticated (this file does not grant them);
-- tenant_has_permission keeps its authenticated EXECUTE.
-- New SECURITY DEFINER functions pin search_path. New tables:
-- none. New view/RPCs get RLS-equivalent gating (see SEC-M8).
--
-- Idempotent: CREATE OR REPLACE, DROP TRIGGER/POLICY IF EXISTS
-- + CREATE, ADD COLUMN IF NOT EXISTS, guarded DO blocks.
-- ═══════════════════════════════════════════════════════════════


-- ── SEC-M1/M2: central session helpers ────────────────────────

-- True unless the caller HAS a verified MFA factor but the
-- session is only aal1. Claim-first: aal2 sessions (the normal
-- post-challenge state) never touch auth.mfa_factors.
CREATE OR REPLACE FUNCTION public.session_aal_satisfied()
RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_has_factor BOOLEAN;
BEGIN
  IF auth.uid() IS NULL THEN
    RETURN true;  -- service_role / seeds: no user session to gate
  END IF;
  IF COALESCE(auth.jwt() ->> 'aal', 'aal1') = 'aal2' THEN
    RETURN true;
  END IF;
  -- aal1: only a problem when a verified factor exists. Dynamic
  -- SQL so a target without the auth.mfa_factors table (very old
  -- self-host) degrades to "no MFA infra, nothing to enforce"
  -- instead of failing every policy evaluation.
  IF to_regclass('auth.mfa_factors') IS NULL THEN
    RETURN true;
  END IF;
  EXECUTE
    'SELECT EXISTS (SELECT 1 FROM auth.mfa_factors '
    || 'WHERE user_id = $1 AND status = ''verified'')'
    INTO v_has_factor
    USING auth.uid();
  RETURN NOT COALESCE(v_has_factor, false);
END;
$$;

REVOKE ALL ON FUNCTION public.session_aal_satisfied()
  FROM PUBLIC, anon, authenticated;

COMMENT ON FUNCTION public.session_aal_satisfied() IS
  '083 SEC-M1: false only when caller has a verified MFA factor '
  'but session aal is aal1. Internal: called by the central '
  'authz helpers (definer context), not granted to clients.';

-- True when the caller's membership in this tenant is flagged
-- must_change_password (059). Per-tenant: a flag in tenant A
-- does not block tenant B.
CREATE OR REPLACE FUNCTION public.caller_must_change_password(
  p_tenant_id UUID
)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.tenant_memberships tm
    WHERE tm.tenant_id = p_tenant_id
      AND tm.user_id = auth.uid()
      AND tm.must_change_password
  );
$$;

REVOKE ALL ON FUNCTION public.caller_must_change_password(UUID)
  FROM PUBLIC, anon, authenticated;

COMMENT ON FUNCTION public.caller_must_change_password(UUID) IS
  '083 SEC-M2: caller''s membership in the tenant is flagged '
  'must_change_password. Internal helper, not client-granted.';


-- ── SEC-M1: is_super_admin / is_platform_admin require aal ────
-- (023 bodies + session_aal_satisfied().)
CREATE OR REPLACE FUNCTION public.is_super_admin()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT public.session_aal_satisfied()
     AND EXISTS (
           SELECT 1 FROM public.super_admins sa
           WHERE sa.user_id = auth.uid()
         );
$$;

CREATE OR REPLACE FUNCTION public.is_platform_admin()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT public.session_aal_satisfied()
     AND (
           EXISTS (
             SELECT 1 FROM public.platform_admins pa
             WHERE pa.user_id = auth.uid()
           )
           OR EXISTS (
             SELECT 1 FROM public.super_admins sa
             WHERE sa.user_id = auth.uid()
           )
         );
$$;


-- ── SEC-M1/M2: is_tenant_member (038 body + aal + flag) ───────
CREATE OR REPLACE FUNCTION public.is_tenant_member(p_tenant_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT public.session_aal_satisfied()
     AND NOT public.caller_must_change_password(p_tenant_id)
     AND EXISTS (
           SELECT 1 FROM public.tenant_memberships tm
           WHERE tm.tenant_id = p_tenant_id
             AND tm.user_id   = auth.uid()
             AND tm.is_active
         )
     AND COALESCE((
           SELECT t.status NOT IN ('suspended', 'expired', 'cancelled')
              AND (t.expires_at IS NULL OR t.expires_at > now())
             FROM public.tenants t
            WHERE t.id = p_tenant_id
         ), false);
$$;


-- ── SEC-M1/M2: tenant_has_permission (049 body + aal + flag) ──
-- Platform branch: aal only (a platform admin's per-tenant
-- must-change flag does not gate platform authority; the flag
-- describes the tenant membership credential, and platform
-- admins must keep managing tenants — same exemption as
-- suspension). Tenant branch: aal + not flagged + active tenant.
CREATE OR REPLACE FUNCTION public.tenant_has_permission(
  p_tenant_id UUID, p_code TEXT
)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT public.is_platform_admin()
      OR (
           public.session_aal_satisfied()
           AND NOT public.caller_must_change_password(p_tenant_id)
           AND public.tenant_is_active(p_tenant_id)
           AND (
             public.user_effective_permission(p_tenant_id, auth.uid(), p_code)
             OR (
                  NOT public.user_code_denied(p_tenant_id, auth.uid(), p_code)
                  AND EXISTS (
                        SELECT 1
                          FROM public.permission_delegations d
                          JOIN public.permissions p ON p.id = d.permission_id
                         WHERE d.tenant_id    = p_tenant_id
                           AND d.delegatee_id = auth.uid()
                           AND p.code         = p_code
                           AND (d.starts_at  IS NULL OR d.starts_at  <= now())
                           AND (d.expires_at IS NULL OR d.expires_at >  now())
                      )
                )
           )
         );
$$;


-- ── SEC-M15 re-assert: user_is_tenant_admin (049 body) ────────
-- Membership branch requires an active tenant (suspension-aware
-- since 049); platform branch suspension-exempt by design.
CREATE OR REPLACE FUNCTION public.user_is_tenant_admin(
  p_tenant_id UUID, p_user_id UUID
)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
           SELECT 1 FROM public.platform_admins pa
            WHERE pa.user_id = p_user_id
         )
      OR (
           public.tenant_is_active(p_tenant_id)
           AND EXISTS (
             SELECT 1 FROM public.tenant_memberships tm
              WHERE tm.tenant_id = p_tenant_id
                AND tm.user_id   = p_user_id
                AND tm.is_active
                AND tm.role IN ('tenant_owner', 'tenant_admin')
           )
         );
$$;

-- 065/066: stays revoked (re-asserted; CREATE OR REPLACE above
-- preserves grants, this makes the posture explicit).
REVOKE ALL ON FUNCTION public.user_is_tenant_admin(UUID, UUID)
  FROM PUBLIC, anon, authenticated;


-- ── SEC-M2: flag timestamp + clear requires a real change ─────
ALTER TABLE public.tenant_memberships
  ADD COLUMN IF NOT EXISTS must_change_password_set_at TIMESTAMPTZ;

-- Existing flagged rows: stamp now, so clearing requires a
-- password change after this migration (a pre-083 change that
-- never cleared the flag does not silently satisfy the check;
-- changing again is always available and is the honest path).
UPDATE public.tenant_memberships
   SET must_change_password_set_at = now()
 WHERE must_change_password
   AND must_change_password_set_at IS NULL;

CREATE OR REPLACE FUNCTION public.tenant_memberships_flag_stamp()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.must_change_password THEN
    -- Stamp when the flag is newly raised (insert, or false→true
    -- re-flag e.g. admin reset). An already-flagged row keeps its
    -- original stamp so unrelated updates cannot move the goalpost.
    IF TG_OP = 'INSERT'
       OR NOT COALESCE(OLD.must_change_password, false) THEN
      NEW.must_change_password_set_at := now();
    END IF;
  ELSE
    NEW.must_change_password_set_at := NULL;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS tenant_memberships_flag_stamp
  ON public.tenant_memberships;
CREATE TRIGGER tenant_memberships_flag_stamp
  BEFORE INSERT OR UPDATE OF must_change_password
  ON public.tenant_memberships
  FOR EACH ROW EXECUTE FUNCTION public.tenant_memberships_flag_stamp();

REVOKE ALL ON FUNCTION public.tenant_memberships_flag_stamp()
  FROM PUBLIC, anon, authenticated;

-- Clear only when the password actually changed after the flag
-- was set (auth.users.updated_at moves on password change).
-- Returns false (flag stays) when it has not — the client
-- already surfaces a failed clear honestly and offers retry;
-- retrying after a real change succeeds. No lockout: the user
-- can always change the password via the Auth API.
CREATE OR REPLACE FUNCTION public.clear_must_change_password(
  p_tenant_id UUID
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_cleared BOOLEAN := false;
BEGIN
  IF auth.uid() IS NULL THEN
    RETURN false;
  END IF;
  UPDATE public.tenant_memberships tm
     SET must_change_password = false
   WHERE tm.tenant_id = p_tenant_id
     AND tm.user_id = auth.uid()
     AND tm.must_change_password IS TRUE
     AND EXISTS (
           SELECT 1 FROM auth.users u
            WHERE u.id = auth.uid()
              AND u.updated_at > COALESCE(
                    tm.must_change_password_set_at,
                    '-infinity'::timestamptz)
         )
  RETURNING true INTO v_cleared;
  RETURN COALESCE(v_cleared, false);
END;
$$;

REVOKE ALL ON FUNCTION public.clear_must_change_password(UUID)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.clear_must_change_password(UUID)
  TO authenticated;

COMMENT ON FUNCTION public.clear_must_change_password(UUID) IS
  '083 SEC-M2 (base 059): clears must_change_password for the '
  'caller''s own membership only when auth.users.updated_at is '
  'after the flag was set (password actually changed since). '
  'Calling the RPC alone no longer self-clears.';


-- ── SEC-M3/M4: certificate serial entropy, verify rate limit,
--    issuance column-guard ─────────────────────────────────────
-- Serial suffix 4 hex (16 bits, md5(random())) → 10 hex
-- (40 bits from a random UUID). Format stays
-- M360-<year>-<seq 6>-<suffix>; old 4-hex serials remain valid
-- (verify paths accept 4–10). certificate_mint is 079 verbatim
-- except the suffix line.
CREATE OR REPLACE FUNCTION public.certificate_mint(
  p_tenant_id UUID,
  p_student_id UUID,
  p_cert_type TEXT,
  p_issued_on DATE DEFAULT CURRENT_DATE
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_name TEXT;
  v_serial TEXT;
  v_id UUID;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '42501';
  END IF;
  IF p_cert_type NOT IN ('character', 'transfer') THEN
    RAISE EXCEPTION 'invalid certificate type' USING ERRCODE = '22023';
  END IF;
  IF NOT public.is_platform_admin()
     AND NOT (public.is_tenant_member(p_tenant_id)
              AND public.tenant_has_permission(
                    p_tenant_id, 'certificates.issue')) THEN
    RAISE EXCEPTION 'certificates.issue permission required'
      USING ERRCODE = '42501';
  END IF;

  SELECT name INTO v_name
  FROM public.students
  WHERE id = p_student_id AND tenant_id = p_tenant_id;
  IF v_name IS NULL THEN
    RAISE EXCEPTION 'student not found in tenant' USING ERRCODE = 'P0002';
  END IF;

  -- 083 SEC-M3: 10 hex chars (40 bits) from gen_random_uuid()
  -- instead of 4 hex from md5(random()).
  v_serial := 'M360-' || to_char(COALESCE(p_issued_on, CURRENT_DATE), 'YYYY')
    || '-' || lpad(nextval('public.certificate_serial_seq')::text, 6, '0')
    || '-' || upper(substr(md5(gen_random_uuid()::text), 1, 10));

  INSERT INTO public.certificate_issuances
    (tenant_id, student_id, cert_type, serial, student_name,
     issued_on, issued_by)
  VALUES
    (p_tenant_id, p_student_id, p_cert_type, v_serial, v_name,
     COALESCE(p_issued_on, CURRENT_DATE), auth.uid())
  RETURNING id INTO v_id;

  RETURN jsonb_build_object(
    'id', v_id, 'serial', v_serial, 'student_name', v_name,
    'cert_type', p_cert_type,
    'issued_on', COALESCE(p_issued_on, CURRENT_DATE));
END;
$$;

REVOKE ALL ON FUNCTION public.certificate_mint(UUID, UUID, TEXT, DATE)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.certificate_mint(UUID, UUID, TEXT, DATE)
  TO authenticated;

-- Authenticated verify was un-rate-limited (enumeration oracle
-- for any logged-in user). 60/hour/user via the 045
-- edge_rate_limits event log; the public path keeps its
-- 30/hour/IP limit in the verify-certificate Edge Function.
CREATE OR REPLACE FUNCTION public.certificate_verify(p_serial TEXT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v JSONB;
  v_count INT;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '42501';
  END IF;
  IF NOT public.session_aal_satisfied() THEN
    RAISE EXCEPTION 'mfa_required' USING ERRCODE = '42501';
  END IF;
  SELECT count(*) INTO v_count
    FROM public.edge_rate_limits
   WHERE bucket_key = 'certificate_verify:' || auth.uid()::text
     AND created_at > now() - interval '1 hour';
  IF v_count >= 60 THEN
    RAISE EXCEPTION 'certificate_verify: rate limit exceeded, retry later'
      USING ERRCODE = 'P0001';
  END IF;
  INSERT INTO public.edge_rate_limits (bucket_key)
  VALUES ('certificate_verify:' || auth.uid()::text);

  SELECT jsonb_build_object(
           'serial', ci.serial,
           'status', ci.status,
           'cert_type', ci.cert_type,
           'student_name', ci.student_name,
           'issued_on', ci.issued_on,
           'madrasa_name', COALESCE(t.name_urdu, t.name))
    INTO v
  FROM public.certificate_issuances ci
  JOIN public.tenants t ON t.id = ci.tenant_id
  WHERE ci.serial = upper(btrim(p_serial));
  RETURN v;  -- NULL = no such serial (honest not-found)
END;
$$;

REVOKE ALL ON FUNCTION public.certificate_verify(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.certificate_verify(TEXT) TO authenticated;

-- SEC-M4: UPDATE may only flip status active→revoked (plus the
-- updated_at maintenance stamp). Any other column change, and
-- un-revoking, raises — for platform admins too. No-JWT
-- (service_role/seeds) bypass preserved like 080's guard.
CREATE OR REPLACE FUNCTION public.certificate_issuances_column_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NULL THEN
    RETURN NEW;
  END IF;
  IF EXISTS (
    SELECT 1
      FROM jsonb_each(to_jsonb(NEW)) AS n(key, value)
      JOIN jsonb_each(to_jsonb(OLD)) AS o(key, value) ON o.key = n.key
     WHERE n.value IS DISTINCT FROM o.value
       AND n.key NOT IN ('status', 'updated_at')
  ) THEN
    RAISE EXCEPTION
      'certificate_issuances: only status (active to revoked) may change';
  END IF;
  IF NEW.status IS DISTINCT FROM OLD.status
     AND NOT (OLD.status = 'active' AND NEW.status = 'revoked') THEN
    RAISE EXCEPTION
      'certificate_issuances: status may only change active to revoked';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS certificate_issuances_column_guard
  ON public.certificate_issuances;
CREATE TRIGGER certificate_issuances_column_guard
  BEFORE UPDATE ON public.certificate_issuances
  FOR EACH ROW EXECUTE FUNCTION public.certificate_issuances_column_guard();

REVOKE ALL ON FUNCTION public.certificate_issuances_column_guard()
  FROM PUBLIC, anon, authenticated;


-- ── SEC-M7: announcements audience filtering in RLS ───────────
-- Evidence: the client writes `target` ∈ all/teachers/parents/
-- students/specific (lib/data/models/announcement.dart,
-- announcements_screen create dialog; parent portal filters
-- target IN (all, parents) client-side). The legacy `target_role`
-- ∈ all/admin/teacher/parent (01_schema) is still written by
-- demo seeds (047/049) and defaults to 'all', while `target`
-- defaults to 'all' too (05_new_modules) — so NEITHER column
-- alone is authoritative. The helper takes the RESTRICTIVE
-- reading of both: a notice is staff-only if either column says
-- teachers/teacher/admin, parent-visible only if neither says
-- staff-only, etc. Audience rules:
--   all       → any tenant member
--   teachers  → staff (membership role not parent/student)
--   parents   → staff, parent role, or a linked guardian
--   students  → staff, student role, parent role, or guardian
--   specific  → notifications.send holders only (no specific-
--               audience list exists in the schema; fail closed)
-- notifications.send holders (the posters/managers) see all.
-- Staff seeing parents/students notices is deliberate: they
-- posted them and run the madrasa; the audit hole was parents/
-- students reading staff-only notices via the API.
CREATE OR REPLACE FUNCTION public.announcement_audience_allows(
  p_tenant_id UUID,
  p_target TEXT,
  p_target_role TEXT
)
RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role TEXT;
  v_staff_only BOOLEAN;
  v_specific BOOLEAN;
  v_parents BOOLEAN;
  v_students BOOLEAN;
BEGIN
  IF auth.uid() IS NULL THEN
    RETURN false;
  END IF;
  IF public.tenant_has_permission(p_tenant_id, 'notifications.send') THEN
    RETURN true;
  END IF;

  SELECT tm.role INTO v_role
    FROM public.tenant_memberships tm
   WHERE tm.tenant_id = p_tenant_id
     AND tm.user_id = auth.uid()
     AND tm.is_active;
  IF v_role IS NULL THEN
    RETURN false;  -- not a member (platform handled by policy)
  END IF;

  v_specific := COALESCE(p_target, 'all') = 'specific';
  IF v_specific THEN
    RETURN false;  -- send-holders already returned above
  END IF;
  v_staff_only := COALESCE(p_target, 'all') = 'teachers'
               OR COALESCE(p_target_role, 'all') IN ('teacher', 'admin');
  v_parents := COALESCE(p_target, 'all') = 'parents'
            OR COALESCE(p_target_role, 'all') = 'parent';
  v_students := COALESCE(p_target, 'all') = 'students';

  IF v_role NOT IN ('parent', 'student') THEN
    RETURN true;  -- staff see every non-specific audience
  END IF;
  IF v_staff_only THEN
    RETURN false;
  END IF;
  IF v_role = 'parent' THEN
    -- Parent role: all / parents / students notices. (Guardian
    -- link without the parent role is handled below.)
    RETURN true;
  END IF;
  -- student role: all + students notices only.
  IF v_parents AND NOT v_students THEN
    RETURN false;
  END IF;
  RETURN true;
END;
$$;

-- Called directly from RLS policies → authenticated needs
-- EXECUTE (auth.uid()-bound; reveals only the caller's own
-- audience membership, same posture as tenant_has_permission).
REVOKE ALL ON FUNCTION
  public.announcement_audience_allows(UUID, TEXT, TEXT)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  public.announcement_audience_allows(UUID, TEXT, TEXT)
  TO authenticated;

COMMENT ON FUNCTION
  public.announcement_audience_allows(UUID, TEXT, TEXT) IS
  '083 SEC-M7: server-side announcement audience check over '
  'both target (client) and target_role (legacy), restrictive '
  'reading. Staff see non-specific; parents/students never '
  'see staff-only; specific = notifications.send only.';

-- Guardian-link members whose role is not 'parent' still need
-- parents/students/all notices: the SELECT policy adds that
-- branch explicitly (is_guardian_of any student in tenant).
DROP POLICY IF EXISTS announcements_select_tenant
  ON public.announcements;
CREATE POLICY announcements_select_tenant
  ON public.announcements FOR SELECT USING (
    public.is_platform_admin()
    OR (
      public.is_tenant_member(announcements.tenant_id)
      AND (
        public.tenant_has_permission(
          announcements.tenant_id, 'notifications.view')
        OR announcements.is_active = TRUE
      )
      AND (
        public.announcement_audience_allows(
          announcements.tenant_id,
          announcements.target,
          announcements.target_role)
        OR (
          COALESCE(announcements.target, 'all')
            IN ('all', 'parents', 'students')
          AND COALESCE(announcements.target_role, 'all')
            NOT IN ('teacher', 'admin')
          AND EXISTS (
            SELECT 1 FROM public.students s
             WHERE s.tenant_id = announcements.tenant_id
               AND public.is_guardian_of(
                     announcements.tenant_id, s.id))
        )
      )
    )
  );

-- UPDATE USING was view-or-active (any member could target any
-- row; WITH CHECK send saved it). Align USING with SELECT.
DROP POLICY IF EXISTS announcements_update_tenant
  ON public.announcements;
CREATE POLICY announcements_update_tenant
  ON public.announcements FOR UPDATE USING (
    public.is_platform_admin()
    OR (
      public.is_tenant_member(announcements.tenant_id)
      AND public.tenant_has_permission(
            announcements.tenant_id, 'notifications.send')
    )
  ) WITH CHECK (
    public.is_platform_admin()
    OR (
      public.is_tenant_member(announcements.tenant_id)
      AND public.tenant_has_permission(
            announcements.tenant_id, 'notifications.send')
    )
  );


-- ── SEC-M8: CNIC / custom_values whole-row visibility ─────────
-- PARTIAL by design, remainder documented precisely:
-- Column-level REVOKE on students (father_cnic, mother_cnic,
-- guardian_cnic, b_form_no, custom_values) cannot land yet:
-- the sync pull fetches students with select() (all columns,
-- lib/core/sync/sync_types.dart fetchLivePage) and the local
-- envelope stores the whole row, so revoking a column breaks
-- sync for EVERY user including admins (one `authenticated`
-- role serves all). Closing this needs a client wave first:
-- pull/read via students_redacted + fetch sensitive fields via
-- student_sensitive_fields() only on screens that need them,
-- THEN a follow-up migration revokes the columns. Until then
-- students.view holders and guardians can still read the CNIC
-- columns through the table — this migration ships the
-- narrowing surface that client wave needs, and does not
-- pretend the hole is closed.
-- Views use security_invoker so the underlying RLS policies
-- (students.view / guardian / staff.view) still apply.
DO $$
DECLARE
  v_cols TEXT;
BEGIN
  SELECT string_agg(quote_ident(column_name), ', ' ORDER BY ordinal_position)
    INTO v_cols
    FROM information_schema.columns
   WHERE table_schema = 'public' AND table_name = 'students'
     AND column_name NOT IN (
           'father_cnic', 'mother_cnic', 'guardian_cnic',
           'b_form_no', 'custom_values');
  EXECUTE 'DROP VIEW IF EXISTS public.students_redacted';
  EXECUTE 'CREATE VIEW public.students_redacted '
       || 'WITH (security_invoker = true) AS SELECT '
       || v_cols || ' FROM public.students';

  SELECT string_agg(quote_ident(column_name), ', ' ORDER BY ordinal_position)
    INTO v_cols
    FROM information_schema.columns
   WHERE table_schema = 'public' AND table_name = 'staff'
     AND column_name NOT IN ('cnic', 'salary', 'custom_values');
  EXECUTE 'DROP VIEW IF EXISTS public.staff_redacted';
  EXECUTE 'CREATE VIEW public.staff_redacted '
       || 'WITH (security_invoker = true) AS SELECT '
       || v_cols || ' FROM public.staff';
END $$;

REVOKE ALL ON public.students_redacted FROM PUBLIC, anon;
REVOKE ALL ON public.staff_redacted FROM PUBLIC, anon;
GRANT SELECT ON public.students_redacted TO authenticated;
GRANT SELECT ON public.staff_redacted TO authenticated;

-- Sensitive student fields for the screens that genuinely need
-- them: students.update holders, platform admins, or the
-- student's own guardian. students.view alone is NOT enough —
-- that is the narrowing this RPC exists for.
CREATE OR REPLACE FUNCTION public.student_sensitive_fields(
  p_tenant_id UUID,
  p_student_id UUID
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v JSONB;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '42501';
  END IF;
  IF NOT (
    public.is_platform_admin()
    OR (public.is_tenant_member(p_tenant_id)
        AND public.tenant_has_permission(p_tenant_id, 'students.update'))
    OR (public.session_aal_satisfied()
        AND NOT public.caller_must_change_password(p_tenant_id)
        AND public.is_guardian_of(p_tenant_id, p_student_id))
  ) THEN
    RAISE EXCEPTION 'students.update or guardian link required'
      USING ERRCODE = '42501';
  END IF;
  SELECT jsonb_build_object(
           'father_cnic', s.father_cnic,
           'mother_cnic', s.mother_cnic,
           'guardian_cnic', s.guardian_cnic,
           'b_form_no', s.b_form_no,
           'custom_values', s.custom_values)
    INTO v
    FROM public.students s
   WHERE s.id = p_student_id AND s.tenant_id = p_tenant_id;
  RETURN v;
END;
$$;

REVOKE ALL ON FUNCTION public.student_sensitive_fields(UUID, UUID)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.student_sensitive_fields(UUID, UUID)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.staff_sensitive_fields(
  p_tenant_id UUID,
  p_staff_id UUID
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v JSONB;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '42501';
  END IF;
  IF NOT (
    public.is_platform_admin()
    OR (public.is_tenant_member(p_tenant_id)
        AND public.tenant_has_permission(p_tenant_id, 'staff.update'))
  ) THEN
    RAISE EXCEPTION 'staff.update required' USING ERRCODE = '42501';
  END IF;
  SELECT jsonb_build_object(
           'cnic', s.cnic,
           'salary', s.salary,
           'custom_values', s.custom_values)
    INTO v
    FROM public.staff s
   WHERE s.id = p_staff_id AND s.tenant_id = p_tenant_id;
  RETURN v;
END;
$$;

REVOKE ALL ON FUNCTION public.staff_sensitive_fields(UUID, UUID)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.staff_sensitive_fields(UUID, UUID)
  TO authenticated;


-- ── SEC-M9: storage bucket size/MIME limits + extension guard ─
-- Buckets had NULL file_size_limit / allowed_mime_types (live),
-- so direct Storage writes bypassed upload-image's sniffing and
-- caps entirely; the PUBLIC tenant-logos bucket was arbitrary
-- file hosting incl. SVG. Limits mirror upload-image KINDS
-- (logo 5 MiB, photos 2 MiB, PNG/JPEG/WebP only — no SVG).
-- Direct writes cannot be revoked outright: the offline photo
-- queue uploads bytes directly (sync_push uploadBinary), so the
-- insert/update policies additionally require an image file
-- extension. Residual (documented): bucket MIME checks trust
-- the declared content-type; a polyglot renamed .png with a
-- png content-type can still be stored, but is served as
-- image/png from a tenant-scoped path, never as SVG/HTML.
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
     WHERE table_schema = 'storage' AND table_name = 'buckets'
       AND column_name = 'file_size_limit'
  ) THEN
    UPDATE storage.buckets
       SET file_size_limit = 5242880,
           allowed_mime_types = ARRAY['image/png', 'image/jpeg', 'image/webp']
     WHERE id = 'tenant-logos';
    UPDATE storage.buckets
       SET file_size_limit = 2097152,
           allowed_mime_types = ARRAY['image/png', 'image/jpeg', 'image/webp']
     WHERE id IN ('student-photos', 'staff-photos');
    -- Export writer was removed (Wave 5); cap the inert bucket
    -- anyway so it cannot become unbounded PII storage.
    UPDATE storage.buckets
       SET file_size_limit = 104857600,
           allowed_mime_types = ARRAY['application/json', 'application/zip']
     WHERE id = 'tenant-exports';
  ELSE
    RAISE NOTICE '083 SEC-M9: storage.buckets has no '
      'file_size_limit column; bucket limits skipped';
  END IF;
END $$;

-- Extension guard on direct writes (008/024 policies recreated
-- with the name check; permission logic unchanged).
DROP POLICY IF EXISTS "student_photos_insert_tenant" ON storage.objects;
CREATE POLICY "student_photos_insert_tenant"
  ON storage.objects FOR INSERT
  WITH CHECK (
    bucket_id = 'student-photos'
    AND lower(name) ~ '\.(png|jpe?g|webp)$'
    AND (
      public.is_platform_admin()
      OR (
        public.is_tenant_member(public.storage_path_tenant(name))
        AND public.tenant_has_permission(
              public.storage_path_tenant(name), 'students.update')
      )
    )
  );
DROP POLICY IF EXISTS "student_photos_update_tenant" ON storage.objects;
CREATE POLICY "student_photos_update_tenant"
  ON storage.objects FOR UPDATE
  USING (
    bucket_id = 'student-photos'
    AND (
      public.is_platform_admin()
      OR (
        public.is_tenant_member(public.storage_path_tenant(name))
        AND public.tenant_has_permission(
              public.storage_path_tenant(name), 'students.update')
      )
    )
  )
  WITH CHECK (
    bucket_id = 'student-photos'
    AND lower(name) ~ '\.(png|jpe?g|webp)$'
    AND (
      public.is_platform_admin()
      OR (
        public.is_tenant_member(public.storage_path_tenant(name))
        AND public.tenant_has_permission(
              public.storage_path_tenant(name), 'students.update')
      )
    )
  );

DROP POLICY IF EXISTS "staff_photos_insert_tenant" ON storage.objects;
CREATE POLICY "staff_photos_insert_tenant"
  ON storage.objects FOR INSERT
  WITH CHECK (
    bucket_id = 'staff-photos'
    AND lower(name) ~ '\.(png|jpe?g|webp)$'
    AND (
      public.is_platform_admin()
      OR (
        public.is_tenant_member(public.storage_path_tenant(name))
        AND public.tenant_has_permission(
              public.storage_path_tenant(name), 'staff.update')
      )
    )
  );
DROP POLICY IF EXISTS "staff_photos_update_tenant" ON storage.objects;
CREATE POLICY "staff_photos_update_tenant"
  ON storage.objects FOR UPDATE
  USING (
    bucket_id = 'staff-photos'
    AND (
      public.is_platform_admin()
      OR (
        public.is_tenant_member(public.storage_path_tenant(name))
        AND public.tenant_has_permission(
              public.storage_path_tenant(name), 'staff.update')
      )
    )
  )
  WITH CHECK (
    bucket_id = 'staff-photos'
    AND lower(name) ~ '\.(png|jpe?g|webp)$'
    AND (
      public.is_platform_admin()
      OR (
        public.is_tenant_member(public.storage_path_tenant(name))
        AND public.tenant_has_permission(
              public.storage_path_tenant(name), 'staff.update')
      )
    )
  );

DROP POLICY IF EXISTS "tenant_logos_insert_tenant" ON storage.objects;
CREATE POLICY "tenant_logos_insert_tenant"
  ON storage.objects FOR INSERT
  WITH CHECK (
    bucket_id = 'tenant-logos'
    AND lower(name) ~ '\.(png|jpe?g|webp)$'
    AND public.storage_path_tenant(name) IS NOT NULL
    AND (
      public.is_platform_admin()
      OR (
        public.is_tenant_member(public.storage_path_tenant(name))
        AND public.tenant_has_permission(
              public.storage_path_tenant(name), 'settings.update')
      )
    )
  );
DROP POLICY IF EXISTS "tenant_logos_update_tenant" ON storage.objects;
CREATE POLICY "tenant_logos_update_tenant"
  ON storage.objects FOR UPDATE
  USING (
    bucket_id = 'tenant-logos'
    AND public.storage_path_tenant(name) IS NOT NULL
    AND (
      public.is_platform_admin()
      OR (
        public.is_tenant_member(public.storage_path_tenant(name))
        AND public.tenant_has_permission(
              public.storage_path_tenant(name), 'settings.update')
      )
    )
  )
  WITH CHECK (
    bucket_id = 'tenant-logos'
    AND lower(name) ~ '\.(png|jpe?g|webp)$'
    AND public.storage_path_tenant(name) IS NOT NULL
    AND (
      public.is_platform_admin()
      OR (
        public.is_tenant_member(public.storage_path_tenant(name))
        AND public.tenant_has_permission(
              public.storage_path_tenant(name), 'settings.update')
      )
    )
  );


-- ── SEC-M11: identity-linkage columns are manager-only ────────
-- staff.user_id (payslip/self reads key off it) and
-- students.parent_user_id (guardian reads key off it) rode the
-- sync envelope: any staff.update / students.update holder
-- could link THEMSELVES to another person's row. Changing the
-- link now requires platform admin, tenant admin, or a user-
-- management code (users.update / roles.assign). Unchanged
-- values in full-row sync updates pass untouched. No-JWT
-- (seeds/service_role, e.g. manage-users) bypass preserved.
CREATE OR REPLACE FUNCTION public.identity_linkage_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_col TEXT := TG_ARGV[0];
  v_old TEXT;
  v_new TEXT;
  v_tenant UUID;
BEGIN
  IF auth.uid() IS NULL THEN
    RETURN NEW;
  END IF;
  v_new := to_jsonb(NEW) ->> v_col;
  v_old := CASE WHEN TG_OP = 'UPDATE'
                THEN to_jsonb(OLD) ->> v_col ELSE NULL END;
  IF v_new IS NOT DISTINCT FROM v_old THEN
    RETURN NEW;
  END IF;
  v_tenant := (to_jsonb(NEW) ->> 'tenant_id')::uuid;
  IF public.is_platform_admin()
     OR public.is_tenant_admin(v_tenant)
     OR public.tenant_has_permission(v_tenant, 'users.update')
     OR public.tenant_has_permission(v_tenant, 'roles.assign') THEN
    RETURN NEW;
  END IF;
  RAISE EXCEPTION
    '%: % may only be changed by a tenant admin or user manager',
    TG_TABLE_NAME, v_col
    USING ERRCODE = '42501';
END;
$$;

DROP TRIGGER IF EXISTS staff_identity_linkage_guard ON public.staff;
CREATE TRIGGER staff_identity_linkage_guard
  BEFORE INSERT OR UPDATE OF user_id ON public.staff
  FOR EACH ROW EXECUTE FUNCTION public.identity_linkage_guard('user_id');

DROP TRIGGER IF EXISTS students_identity_linkage_guard
  ON public.students;
CREATE TRIGGER students_identity_linkage_guard
  BEFORE INSERT OR UPDATE OF parent_user_id ON public.students
  FOR EACH ROW
  EXECUTE FUNCTION public.identity_linkage_guard('parent_user_id');

REVOKE ALL ON FUNCTION public.identity_linkage_guard()
  FROM PUBLIC, anon, authenticated;


-- ── SEC-M13: canteen_record_sale idempotency key ──────────────
-- Timeout ≠ failure: a retried sale double-decremented stock.
-- Optional p_idempotency_key (client sends a stable key per
-- sale attempt; old clients omitting it keep working but stay
-- un-deduped until they send one — client wiring is a separate
-- file owned by another wave). Same key + same sale returns
-- the original with duplicate=true; same key + different sale
-- raises. Unique partial index makes concurrent retries safe:
-- the loser's transaction (incl. stock decrement) rolls back.
ALTER TABLE public.canteen_sales
  ADD COLUMN IF NOT EXISTS idempotency_key TEXT;

CREATE UNIQUE INDEX IF NOT EXISTS ux_canteen_sales_idempotency
  ON public.canteen_sales (tenant_id, idempotency_key)
  WHERE idempotency_key IS NOT NULL;

DROP FUNCTION IF EXISTS
  public.canteen_record_sale(UUID, UUID, INT, UUID);

CREATE OR REPLACE FUNCTION public.canteen_record_sale(
  p_tenant_id       UUID,
  p_item_id         UUID,
  p_qty             INT,
  p_student_id      UUID DEFAULT NULL,
  p_idempotency_key TEXT DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_price NUMERIC(12,2);
  v_sale  UUID;
  v_key   TEXT := NULLIF(btrim(p_idempotency_key), '');
  v_existing RECORD;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'canteen_sale: not authenticated';
  END IF;
  IF NOT public.is_tenant_member(p_tenant_id) THEN
    RAISE EXCEPTION 'canteen_sale: not an active member of tenant';
  END IF;
  IF NOT public.tenant_has_permission(p_tenant_id, 'canteen.manage') THEN
    RAISE EXCEPTION 'canteen_sale: missing canteen.manage permission';
  END IF;
  IF p_qty IS NULL OR p_qty <= 0 THEN
    RAISE EXCEPTION 'canteen_sale: qty must be positive';
  END IF;

  IF v_key IS NOT NULL THEN
    SELECT id, item_id, qty, student_id, amount INTO v_existing
      FROM public.canteen_sales
     WHERE tenant_id = p_tenant_id AND idempotency_key = v_key;
    IF FOUND THEN
      IF v_existing.item_id IS DISTINCT FROM p_item_id
         OR v_existing.qty IS DISTINCT FROM p_qty
         OR v_existing.student_id IS DISTINCT FROM p_student_id THEN
        RAISE EXCEPTION
          'canteen_sale: idempotency_key already used for a different sale';
      END IF;
      RETURN jsonb_build_object(
        'sale_id', v_existing.id, 'amount', v_existing.amount,
        'duplicate', true);
    END IF;
  END IF;

  BEGIN
    UPDATE public.canteen_items
       SET stock = stock - p_qty, updated_at = now()
     WHERE id = p_item_id AND tenant_id = p_tenant_id
       AND is_active AND stock >= p_qty
    RETURNING price INTO v_price;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'canteen_sale: item unavailable or stock insufficient';
    END IF;

    INSERT INTO public.canteen_sales
      (tenant_id, item_id, student_id, qty, unit_price, amount,
       recorded_by, idempotency_key)
    VALUES (p_tenant_id, p_item_id, p_student_id, p_qty, v_price,
            v_price * p_qty, auth.uid(), v_key)
    RETURNING id INTO v_sale;
  EXCEPTION WHEN unique_violation THEN
    -- Concurrent retry with the same key won; our stock
    -- decrement rolled back with this sub-transaction.
    SELECT id, amount INTO v_existing
      FROM public.canteen_sales
     WHERE tenant_id = p_tenant_id AND idempotency_key = v_key;
    RETURN jsonb_build_object(
      'sale_id', v_existing.id, 'amount', v_existing.amount,
      'duplicate', true);
  END;

  RETURN jsonb_build_object(
    'sale_id', v_sale, 'amount', v_price * p_qty,
    'duplicate', false);
END;
$$;

REVOKE ALL ON FUNCTION
  public.canteen_record_sale(UUID, UUID, INT, UUID, TEXT)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  public.canteen_record_sale(UUID, UUID, INT, UUID, TEXT)
  TO authenticated;


-- ── SEC-M14: 067 single-column student FKs → composite ────────
-- hifz/namaz/tarbiyat rows could reference a student of ANOTHER
-- tenant (RLS hid the student, the FK allowed the link).
-- Replace each single-column FK with (student_id, tenant_id) →
-- students(id, tenant_id), ON DELETE CASCADE preserved.
-- Fails loudly if cross-tenant rows already exist (staging
-- must clean them first — silently deleting records is worse).
DO $$
DECLARE
  v_table TEXT;
  v_con TEXT;
BEGIN
  FOREACH v_table IN ARRAY ARRAY[
    'hifz_daily_records', 'student_hifz_progress',
    'namaz_daily_records', 'tarbiyat_daily_records']
  LOOP
    IF EXISTS (
      SELECT 1 FROM pg_constraint
       WHERE conrelid = ('public.' || v_table)::regclass
         AND conname = v_table || '_student_tenant_fk'
    ) THEN
      CONTINUE;
    END IF;
    -- Drop the legacy single-column FK on student_id, whatever
    -- its generated name is.
    FOR v_con IN
      SELECT conname FROM pg_constraint
       WHERE conrelid = ('public.' || v_table)::regclass
         AND contype = 'f'
         AND pg_get_constraintdef(oid) LIKE
             'FOREIGN KEY (student_id) REFERENCES%'
    LOOP
      EXECUTE format('ALTER TABLE public.%I DROP CONSTRAINT %I',
                     v_table, v_con);
    END LOOP;
    EXECUTE format(
      'ALTER TABLE public.%I ADD CONSTRAINT %I '
      || 'FOREIGN KEY (student_id, tenant_id) '
      || 'REFERENCES public.students(id, tenant_id) '
      || 'ON DELETE CASCADE',
      v_table, v_table || '_student_tenant_fk');
  END LOOP;
END $$;


-- ── SEC-M16: attribution columns server-stamped ───────────────
-- recorded_by / created_by / marked_by / posted_by_user_id /
-- attendance.teacher_id were client-supplied. Now:
--   * INSERT: stamped auth.uid(), EXCEPT the teacher-PIN flow:
--     when the tenant has teacher_pin_enabled (077) and the
--     supplied value is a linked staff user of this tenant, it
--     is kept — that is the documented shared-phone attribution
--     model (PIN is device-local attribution, never a security
--     boundary; 077 header). With PIN disabled, or a supplied
--     value that is not linked staff, the stamp is auth.uid().
--     Tradeoff, stated plainly: with PIN enabled, an API caller
--     can still attribute to any linked ustaz — exactly the
--     trust the PIN model already places in the shared device.
--     Disabling PIN in tenant settings closes it completely.
--   * UPDATE: created_by/posted_by_user_id are immutable
--     (restored from OLD); recorded_by/marked_by/teacher_id
--     re-stamp under the same rule when changed.
--   * No-JWT (seeds/service_role/RPC-internal) untouched.
-- Finance created_by is not re-stamped here: money RPCs already
-- validate/stamp it server-side (054 p_collected_by member
-- check, 070/072 auth.uid(), 081 strips client created_by).
CREATE OR REPLACE FUNCTION public.stamp_attribution()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_col TEXT := TG_ARGV[0];
  v_mode TEXT := TG_ARGV[1];  -- 'pin' | 'created'
  v_old TEXT;
  v_new TEXT;
  v_tenant UUID;
  v_pin_ok BOOLEAN := false;
BEGIN
  IF auth.uid() IS NULL THEN
    RETURN NEW;
  END IF;
  v_new := to_jsonb(NEW) ->> v_col;
  v_old := CASE WHEN TG_OP = 'UPDATE'
                THEN to_jsonb(OLD) ->> v_col ELSE NULL END;

  IF TG_OP = 'UPDATE' AND v_mode = 'created' THEN
    -- Creator attribution never changes after insert.
    NEW := jsonb_populate_record(
      NEW, jsonb_build_object(v_col, v_old));
    RETURN NEW;
  END IF;
  IF TG_OP = 'UPDATE' AND v_new IS NOT DISTINCT FROM v_old THEN
    RETURN NEW;
  END IF;
  IF v_new IS NOT NULL AND v_new = auth.uid()::text THEN
    RETURN NEW;
  END IF;

  v_tenant := (to_jsonb(NEW) ->> 'tenant_id')::uuid;
  IF v_mode = 'pin' AND v_new IS NOT NULL AND v_tenant IS NOT NULL THEN
    SELECT COALESCE(ts.teacher_pin_enabled, false)
       AND EXISTS (
             SELECT 1 FROM public.staff st
              WHERE st.tenant_id = v_tenant
                AND st.user_id = v_new::uuid
                AND st.is_active)
      INTO v_pin_ok
      FROM public.tenant_settings ts
     WHERE ts.tenant_id = v_tenant;
  END IF;

  IF NOT COALESCE(v_pin_ok, false) THEN
    NEW := jsonb_populate_record(
      NEW, jsonb_build_object(v_col, auth.uid()::text));
  END IF;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.stamp_attribution()
  FROM PUBLIC, anon, authenticated;

-- PIN-attributed record tables (067/073/076 + attendance).
DROP TRIGGER IF EXISTS hifz_daily_records_stamp_attribution
  ON public.hifz_daily_records;
CREATE TRIGGER hifz_daily_records_stamp_attribution
  BEFORE INSERT OR UPDATE ON public.hifz_daily_records
  FOR EACH ROW
  EXECUTE FUNCTION public.stamp_attribution('recorded_by', 'pin');

DROP TRIGGER IF EXISTS namaz_daily_records_stamp_attribution
  ON public.namaz_daily_records;
CREATE TRIGGER namaz_daily_records_stamp_attribution
  BEFORE INSERT OR UPDATE ON public.namaz_daily_records
  FOR EACH ROW
  EXECUTE FUNCTION public.stamp_attribution('recorded_by', 'pin');

DROP TRIGGER IF EXISTS tarbiyat_daily_records_stamp_attribution
  ON public.tarbiyat_daily_records;
CREATE TRIGGER tarbiyat_daily_records_stamp_attribution
  BEFORE INSERT OR UPDATE ON public.tarbiyat_daily_records
  FOR EACH ROW
  EXECUTE FUNCTION public.stamp_attribution('recorded_by', 'pin');

DROP TRIGGER IF EXISTS homework_completions_stamp_attribution
  ON public.homework_completions;
CREATE TRIGGER homework_completions_stamp_attribution
  BEFORE INSERT OR UPDATE ON public.homework_completions
  FOR EACH ROW
  EXECUTE FUNCTION public.stamp_attribution('marked_by', 'pin');

DROP TRIGGER IF EXISTS hostel_roll_calls_stamp_attribution
  ON public.hostel_roll_calls;
CREATE TRIGGER hostel_roll_calls_stamp_attribution
  BEFORE INSERT OR UPDATE ON public.hostel_roll_calls
  FOR EACH ROW
  EXECUTE FUNCTION public.stamp_attribution('marked_by', 'pin');

DROP TRIGGER IF EXISTS attendance_stamp_attribution
  ON public.attendance;
CREATE TRIGGER attendance_stamp_attribution
  BEFORE INSERT OR UPDATE ON public.attendance
  FOR EACH ROW
  EXECUTE FUNCTION public.stamp_attribution('teacher_id', 'pin');

-- Creator-attributed tables (immutable after insert).
DROP TRIGGER IF EXISTS homework_stamp_attribution
  ON public.homework;
CREATE TRIGGER homework_stamp_attribution
  BEFORE INSERT OR UPDATE ON public.homework
  FOR EACH ROW
  EXECUTE FUNCTION public.stamp_attribution('created_by', 'created');

DROP TRIGGER IF EXISTS meetings_stamp_attribution
  ON public.meetings;
CREATE TRIGGER meetings_stamp_attribution
  BEFORE INSERT OR UPDATE ON public.meetings
  FOR EACH ROW
  EXECUTE FUNCTION public.stamp_attribution('created_by', 'created');

DROP TRIGGER IF EXISTS fee_installment_plans_stamp_attribution
  ON public.fee_installment_plans;
CREATE TRIGGER fee_installment_plans_stamp_attribution
  BEFORE INSERT OR UPDATE ON public.fee_installment_plans
  FOR EACH ROW
  EXECUTE FUNCTION public.stamp_attribution('created_by', 'created');

DROP TRIGGER IF EXISTS announcements_stamp_attribution
  ON public.announcements;
CREATE TRIGGER announcements_stamp_attribution
  BEFORE INSERT OR UPDATE ON public.announcements
  FOR EACH ROW
  EXECUTE FUNCTION public.stamp_attribution('posted_by_user_id', 'created');

DROP TRIGGER IF EXISTS canteen_sales_stamp_attribution
  ON public.canteen_sales;
CREATE TRIGGER canteen_sales_stamp_attribution
  BEFORE INSERT OR UPDATE ON public.canteen_sales
  FOR EACH ROW
  EXECUTE FUNCTION public.stamp_attribution('recorded_by', 'created');


-- ── ledger ───────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version)
VALUES ('083_wave_c_security')
ON CONFLICT DO NOTHING;
