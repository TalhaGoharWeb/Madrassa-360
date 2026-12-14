-- ═══════════════════════════════════════════════════════════════════
-- 087_wave_e_security.sql — Wave E: security regressions + bypasses
-- (deep audit 2026-12-14, Area 1). Apply AFTER 086. Idempotent;
-- safe to re-run. DO NOT apply without staging verification (see
-- report): several sections redefine functions from merged bodies.
--
-- 1. REGRESSION (086 from 079 body): certificate_mint serial suffix
--    back to 4 hex AND 085 issued_on bounds dropped. Merged body:
--    086 (idempotency key) + 083 SEC-M3 10-hex entropy + 085 bounds.
-- 2. REGRESSION (086 wrapper from 084 body): sync dedupe applied_by
--    binding (085) dropped. Merged: 086 FK-defer + 085 binding.
--    (Diffed 084/085/086: applied_by was the only 085-only loss.)
-- 3. is_tenant_admin aal2/must-change bypass (SEC-M1/M2 residual):
--    user_is_tenant_admin (083) had neither gate; platform branch
--    was a bare platform_admins EXISTS (also missed super_admins).
--    is_tenant_owner (049) had the same membership-branch gap.
-- 4. Anon-executable definer RPCs (provision_role_templates,
--    ensure_member_scope_rows) + sweep of every public SECURITY
--    DEFINER function: revoke anon/PUBLIC except auth.uid()-bound
--    policy helpers anon must be able to evaluate (they return
--    false for anon; revoking them makes anon policy evaluation
--    error 42501, e.g. platform_config pre-login public read).
--    Legacy unpinned search_path pinned dynamically.
-- 5. tenant_modules: tenant-admin write policy dropped (paid-module
--    self-enable); member SELECT + platform-admin ALL remain.
--    Client writes only from master-admin screens (verified lib/).
-- 6. student-photos guardian policy name-shadowing (040): unqualified
--    `name` inside the students EXISTS bound to students.name.
-- 7. tenant-backups bucket caps (client uploads a .db SQLite file,
--    dest <tenant>/backups/*.db, no explicit content-type) +
--    UPDATE/DELETE restricted to tenant owner/admin (was
--    settings.update). documents bucket capped if it still exists
--    (040 dropped it; live orphan reported by 084/085).
-- 8. Role-RPC ceilings (N-4): ceiling basis is now ROLE-derived
--    permission only — a delegated or per-user-granted code can no
--    longer be laundered into a permanent grant/role/delegation.
--    Deny/role-edit/assign rank protection; grant/delegate target
--    must be an active member; create_tenant_role template copy
--    refuses unheld codes. Owner/platform flows unchanged.
-- 9. log_audit: client RPC rows stamped source='client_rpc' in
--    metadata; reserved system action prefixes platform-only.
--    (Actor was already forced to auth.uid(), tenant to own admin.)
-- 10. Finance approved_by (SEC-M16 residual): server-stamped on
--    approval transition, nulled on draft insert, client edits to
--    approved_by outside a transition are reverted. All tables
--    carrying approved_by+status, not just expenses/income/refunds.
-- 11. Composite tenant FKs: dynamically discovered single-column
--    FKs between tenant tables gain (col, tenant_id) -> (id,
--    tenant_id) NOT VALID constraints (enforced for new writes,
--    existing rows unchecked until VALIDATE — see §11 comment).
-- 12. logo_url: anchored own-prefix regex (was LIKE substring, an
--    external URL containing the substring passed).
-- 13. announcements.send seeded once, mirroring notifications.send
--    grants (sync whitelist requires it; it was never seeded, so
--    announcement sync was permanently forbidden).
--
-- 065/066 posture preserved: authenticated EXECUTE stays on
-- tenant_has_permission / scope_allows / result_class_id /
-- is_guardian_of (policy-invoked); user_effective_permission /
-- user_code_denied / user_is_tenant_admin stay revoked from
-- authenticated and anon. New internal helpers are revoked from
-- PUBLIC, anon AND authenticated (nested definer calls unaffected).
-- ═══════════════════════════════════════════════════════════════════

BEGIN;

-- ── §0 internal helpers for §3/§8 ────────────────────────────────
-- Role-derived permission ONLY (tenant_roles grant minus explicit
-- deny). Deliberately excludes per-user grants and delegations:
-- those are the laundering vectors §8 closes. Oracle-shaped
-- (arbitrary p_user_id) → never granted to clients.
CREATE OR REPLACE FUNCTION public.user_role_permission(
  p_tenant_id UUID, p_user_id UUID, p_code TEXT
)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT NOT public.user_code_denied(p_tenant_id, p_user_id, p_code)
     AND EXISTS (
           SELECT 1
             FROM public.tenant_memberships tm
             JOIN public.tenant_roles tr
               ON tr.tenant_id = tm.tenant_id
              AND tr.key       = tm.role
              AND tr.is_active
             JOIN public.tenant_role_permissions trp
               ON trp.tenant_role_id = tr.id
             JOIN public.permissions p ON p.id = trp.permission_id
            WHERE tm.tenant_id = p_tenant_id
              AND tm.user_id   = p_user_id
              AND tm.is_active
              AND p.code       = p_code
         );
$$;
REVOKE ALL ON FUNCTION public.user_role_permission(UUID, UUID, TEXT)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.user_is_tenant_owner(
  p_tenant_id UUID, p_user_id UUID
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
       AND tm.user_id   = p_user_id
       AND tm.is_active
       AND tm.role      = 'tenant_owner'
  );
$$;
REVOKE ALL ON FUNCTION public.user_is_tenant_owner(UUID, UUID)
  FROM PUBLIC, anon, authenticated;

-- ── §3 is_tenant_admin / is_tenant_owner aal + must-change ───────
-- Session gates apply when the caller checks THEMSELVES (every
-- policy/RPC path: is_tenant_admin delegates with auth.uid()).
-- Checking another user (019 delegation trigger, service_role)
-- must not depend on the caller's session, but that user's own
-- must-change flag still voids their tenant-admin authority.
-- Platform branch: aal-gated for self, must-change-exempt (same
-- exemption as tenant_has_permission's platform branch, 083);
-- super_admins included, matching is_platform_admin().
-- No recursion: session_aal_satisfied / caller_must_change_password
-- (083) read auth.mfa_factors / tenant_memberships directly.
CREATE OR REPLACE FUNCTION public.user_is_tenant_admin(
  p_tenant_id UUID, p_user_id UUID
)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT (p_user_id IS DISTINCT FROM auth.uid()
          OR public.session_aal_satisfied())
     AND (
           EXISTS (
             SELECT 1 FROM public.platform_admins pa
              WHERE pa.user_id = p_user_id
           )
           OR EXISTS (
             SELECT 1 FROM public.super_admins sa
              WHERE sa.user_id = p_user_id
           )
           OR (
                public.tenant_is_active(p_tenant_id)
                AND NOT EXISTS (
                      SELECT 1 FROM public.tenant_memberships mf
                       WHERE mf.tenant_id = p_tenant_id
                         AND mf.user_id   = p_user_id
                         AND mf.must_change_password
                    )
                AND EXISTS (
                      SELECT 1 FROM public.tenant_memberships tm
                       WHERE tm.tenant_id = p_tenant_id
                         AND tm.user_id   = p_user_id
                         AND tm.is_active
                         AND tm.role IN ('tenant_owner', 'tenant_admin')
                    )
              )
         );
$$;
-- 065/066: stays revoked from clients (policy path is the
-- is_tenant_admin wrapper below; nested definer calls unaffected).
REVOKE ALL ON FUNCTION public.user_is_tenant_admin(UUID, UUID)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.user_is_tenant_admin(UUID, UUID)
  TO service_role;

-- is_tenant_admin(p_tenant_id) (020) already delegates to
-- user_is_tenant_admin(p_tenant_id, auth.uid()), so it inherits
-- both gates with no redefinition. It stays anon-executable as a
-- policy helper (returns false for anon; see header §4).

-- is_tenant_owner: 049 body + aal + must-change on the membership
-- branch (platform branch already aal-gated via is_platform_admin).
CREATE OR REPLACE FUNCTION public.is_tenant_owner(p_tenant_id UUID)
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
           AND EXISTS (
             SELECT 1 FROM public.tenant_memberships tm
              WHERE tm.tenant_id = p_tenant_id
                AND tm.user_id   = auth.uid()
                AND tm.is_active
                AND tm.role      = 'tenant_owner'
           )
         );
$$;
REVOKE ALL ON FUNCTION public.is_tenant_owner(UUID)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_tenant_owner(UUID)
  TO authenticated;

-- ── §1 certificate_mint merged body (086 + 083 + 085) ────────────
CREATE OR REPLACE FUNCTION public.certificate_mint(
  p_tenant_id UUID,
  p_student_id UUID,
  p_cert_type TEXT,
  p_issued_on DATE DEFAULT CURRENT_DATE,
  p_idempotency_key UUID DEFAULT NULL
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
  v_existing RECORD;
  v_issued DATE := COALESCE(p_issued_on, CURRENT_DATE);
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '42501';
  END IF;
  IF p_cert_type NOT IN ('character', 'transfer') THEN
    RAISE EXCEPTION 'invalid certificate type' USING ERRCODE = '22023';
  END IF;
  -- 085 (SEC Low, restored in 087 after 086 dropped it): a serial
  -- minted today must not pose as issued in a past year (serial
  -- year derives from issued_on) or in the future. Two years of
  -- backdating covers genuine late issuance; the 085 trigger
  -- backstops direct inserts.
  IF v_issued > CURRENT_DATE OR v_issued < CURRENT_DATE - 730 THEN
    RAISE EXCEPTION 'issued_on out of bounds' USING ERRCODE = '22023';
  END IF;
  IF NOT public.is_platform_admin()
     AND NOT (public.is_tenant_member(p_tenant_id)
              AND public.tenant_has_permission(
                    p_tenant_id, 'certificates.issue')) THEN
    RAISE EXCEPTION 'certificates.issue permission required'
      USING ERRCODE = '42501';
  END IF;

  -- Idempotent replay: same key + same mint returns the original
  -- serial; same key + different mint is a client bug, refused.
  IF p_idempotency_key IS NOT NULL THEN
    SELECT id, serial, student_name, cert_type, issued_on,
           student_id
      INTO v_existing
      FROM public.certificate_issuances
     WHERE tenant_id = p_tenant_id
       AND idempotency_key = p_idempotency_key;
    IF FOUND THEN
      IF v_existing.student_id IS DISTINCT FROM p_student_id
         OR v_existing.cert_type IS DISTINCT FROM p_cert_type THEN
        RAISE EXCEPTION
          'certificate_mint: idempotency_key already used for a different certificate'
          USING ERRCODE = '22023';
      END IF;
      RETURN jsonb_build_object(
        'id', v_existing.id, 'serial', v_existing.serial,
        'student_name', v_existing.student_name,
        'cert_type', v_existing.cert_type,
        'issued_on', v_existing.issued_on,
        'duplicate', true);
    END IF;
  END IF;

  SELECT name INTO v_name
  FROM public.students
  WHERE id = p_student_id AND tenant_id = p_tenant_id;
  IF v_name IS NULL THEN
    RAISE EXCEPTION 'student not found in tenant' USING ERRCODE = 'P0002';
  END IF;

  v_serial := 'M360-' || to_char(v_issued, 'YYYY')
    || '-' || lpad(nextval('public.certificate_serial_seq')::text, 6, '0')
    || '-' || upper(substr(md5(gen_random_uuid()::text), 1, 10));

  BEGIN
    INSERT INTO public.certificate_issuances
      (tenant_id, student_id, cert_type, serial, student_name,
       issued_on, issued_by, idempotency_key)
    VALUES
      (p_tenant_id, p_student_id, p_cert_type, v_serial, v_name,
       v_issued, auth.uid(),
       p_idempotency_key)
    RETURNING id INTO v_id;
  EXCEPTION WHEN unique_violation THEN
    -- Concurrent retry with the same key won the race; return its
    -- serial instead of erroring (our serial sequence value is
    -- simply skipped — gaps are harmless, duplicates are not).
    IF p_idempotency_key IS NULL THEN RAISE; END IF;
    SELECT id, serial, student_name, cert_type, issued_on
      INTO v_existing
      FROM public.certificate_issuances
     WHERE tenant_id = p_tenant_id
       AND idempotency_key = p_idempotency_key;
    IF NOT FOUND THEN RAISE; END IF;
    RETURN jsonb_build_object(
      'id', v_existing.id, 'serial', v_existing.serial,
      'student_name', v_existing.student_name,
      'cert_type', v_existing.cert_type,
      'issued_on', v_existing.issued_on,
      'duplicate', true);
  END;

  RETURN jsonb_build_object(
    'id', v_id, 'serial', v_serial, 'student_name', v_name,
    'cert_type', p_cert_type,
    'issued_on', v_issued,
    'duplicate', false);
END;
$$;REVOKE ALL ON FUNCTION
  public.certificate_mint(UUID, UUID, TEXT, DATE, UUID)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  public.certificate_mint(UUID, UUID, TEXT, DATE, UUID)
  TO authenticated;

-- ── §2 sync_apply_idempotent merged body (086 + 085) ─────────────
ALTER TABLE public.sync_applied_ops
  ADD COLUMN IF NOT EXISTS applied_by UUID;

CREATE OR REPLACE FUNCTION public.sync_apply_idempotent(
  p_entity        TEXT,
  p_entity_id     UUID,
  p_base_revision INT,
  p_payload       JSONB,
  p_op            TEXT,
  p_operation_id  TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_existing   RECORD;
  v_result     JSONB;
  v_tenant     UUID;
  v_fingerprint TEXT;
BEGIN
  IF p_operation_id IS NULL OR p_operation_id = '' THEN
    BEGIN
      RETURN public.sync_apply(
        p_entity, p_entity_id, p_base_revision, p_payload, p_op)
        || jsonb_build_object('server_time', now());
    EXCEPTION WHEN foreign_key_violation THEN
      RETURN jsonb_build_object(
        'ok', false, 'reason', 'fk_parent_missing',
        'server_time', now());
    END;
  END IF;

  BEGIN
    v_tenant := NULLIF(p_payload->>'tenant_id', '')::UUID;
  EXCEPTION WHEN OTHERS THEN
    v_tenant := NULL;
  END;

  IF v_tenant IS NULL THEN
    BEGIN
      RETURN public.sync_apply(
        p_entity, p_entity_id, p_base_revision, p_payload, p_op)
        || jsonb_build_object('server_time', now());
    EXCEPTION WHEN foreign_key_violation THEN
      RETURN jsonb_build_object(
        'ok', false, 'reason', 'fk_parent_missing',
        'server_time', now());
    END;
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtext(v_tenant::TEXT), hashtext(p_operation_id));

  v_fingerprint := md5(
    p_entity || '|' || COALESCE(p_entity_id::TEXT, '') || '|' ||
    p_op || '|' || COALESCE(p_base_revision::TEXT, '') || '|' ||
    COALESCE(p_payload::TEXT, ''));

  SELECT result, entity, entity_id, request_fingerprint, applied_by
    INTO v_existing
    FROM public.sync_applied_ops
   WHERE tenant_id = v_tenant
     AND operation_id = p_operation_id;

  IF FOUND THEN
    IF NOT public.is_tenant_member(v_tenant) THEN
      RAISE EXCEPTION 'sync_apply_idempotent: not an active member of tenant';
    END IF;
    IF v_existing.entity IS DISTINCT FROM p_entity
       OR v_existing.entity_id IS DISTINCT FROM p_entity_id
       OR (v_existing.request_fingerprint IS NOT NULL
           AND v_existing.request_fingerprint <> v_fingerprint) THEN
      RETURN jsonb_build_object(
        'ok', false,
        'reason', 'operation_id_reuse',
        'server_time', now());
    END IF;
    -- 085 (SEC Low, restored in 087 after 086 dropped it): a stored
    -- result replays ONLY to the user who applied it. Legacy rows
    -- (applied_by NULL, pre-085) still replay on exact fingerprint
    -- and are bound to the first replayer below.
    IF v_existing.applied_by IS NOT NULL
       AND v_existing.applied_by IS DISTINCT FROM auth.uid() THEN
      RETURN jsonb_build_object(
        'ok', false,
        'reason', 'operation_id_reuse',
        'server_time', now());
    END IF;
    IF v_existing.applied_by IS NULL THEN
      UPDATE public.sync_applied_ops
         SET applied_by = auth.uid()
       WHERE tenant_id = v_tenant AND operation_id = p_operation_id;
    END IF;
    RETURN v_existing.result
      || jsonb_build_object('already_applied', true, 'server_time', now());
  END IF;

  BEGIN
    v_result := public.sync_apply(
      p_entity, p_entity_id, p_base_revision, p_payload, p_op);
  EXCEPTION WHEN foreign_key_violation THEN
    -- Parent not on the server yet: deferrable, NOT applied, NOT
    -- recorded — the same operation_id replays after the parent.
    RETURN jsonb_build_object(
      'ok', false, 'reason', 'fk_parent_missing',
      'server_time', now());
  END;

  BEGIN
    INSERT INTO public.sync_applied_ops
      (operation_id, tenant_id, entity, entity_id, result,
       request_fingerprint, applied_by)
    VALUES
      (p_operation_id, v_tenant, p_entity, p_entity_id, v_result,
       v_fingerprint, auth.uid())
    ON CONFLICT (tenant_id, operation_id) DO NOTHING;
  EXCEPTION WHEN OTHERS THEN
    NULL;
  END;

  RETURN v_result || jsonb_build_object('server_time', now());
END;
$$;REVOKE ALL ON FUNCTION
  public.sync_apply_idempotent(TEXT, UUID, INT, JSONB, TEXT, TEXT)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  public.sync_apply_idempotent(TEXT, UUID, INT, JSONB, TEXT, TEXT)
  TO authenticated, service_role;

-- ── §5 tenant_modules: writes platform-admin only ────────────────
-- Member SELECT ("members read tenant modules", 004) and platform
-- ALL ("platform admins manage tenant modules", 003) remain.
DROP POLICY IF EXISTS "tenant admins manage tenant modules"
  ON public.tenant_modules;

-- ── §6 student-photos guardian policy: qualify storage.objects ───
-- 040 body with storage.objects.name inside the EXISTS (unqualified
-- `name` bound to students.name, so guardian access never matched
-- and a crafted student name could match every object).
DROP POLICY IF EXISTS "student_photos_select_tenant" ON storage.objects;
CREATE POLICY "student_photos_select_tenant"
  ON storage.objects FOR SELECT
  USING (
    bucket_id = 'student-photos'
    AND (
      public.is_platform_admin()
      OR (
        public.is_tenant_member(public.storage_path_tenant(name))
        AND (
          public.tenant_has_permission(public.storage_path_tenant(name), 'students.view')
          OR EXISTS (
            SELECT 1 FROM public.students s
            WHERE s.id = public.storage_photo_student_id(storage.objects.name)
              AND s.tenant_id = public.storage_path_tenant(storage.objects.name)
              AND s.parent_user_id = auth.uid()
          )
        )
      )
    )
  );

-- ── §7 bucket caps + tenant-backups UPDATE/DELETE owner/admin ────
-- Client backup file: <tenant>/backups/madrassa360-backup-*.db
-- (SQLite), uploaded via uploadBinary with NO explicit content
-- type, so the allow-list must include the octet-stream default
-- plus sqlite/zip/json. 200 MiB cap (whole-DB file; exports cap
-- at 100 MiB in 083, a large madrasa DB can exceed that).
-- documents: unwired since 040 dropped it; cap the live orphan
-- if present (25 MiB, common document types + octet-stream).
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
     WHERE table_schema = 'storage' AND table_name = 'buckets'
       AND column_name = 'file_size_limit'
  ) THEN
    UPDATE storage.buckets
       SET public = FALSE,
           file_size_limit = 209715200,
           allowed_mime_types = ARRAY[
             'application/octet-stream',
             'application/vnd.sqlite3',
             'application/x-sqlite3',
             'application/zip',
             'application/json']
     WHERE id = 'tenant-backups';
    UPDATE storage.buckets
       SET public = FALSE,
           file_size_limit = 26214400,
           allowed_mime_types = ARRAY[
             'application/octet-stream',
             'application/pdf',
             'application/msword',
             'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
             'application/vnd.ms-excel',
             'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
             'text/plain', 'text/csv',
             'image/png', 'image/jpeg', 'image/webp']
     WHERE id = 'documents';
  ELSE
    RAISE NOTICE '087: storage.buckets has no file_size_limit '
      'column; bucket limits skipped';
  END IF;
END $$;

-- UPDATE/DELETE: tenant owner/admin (is_tenant_admin, now aal +
-- must-change gated) or platform admin. SELECT/INSERT keep the
-- 086 settings.update gate (restore/backup flows). RLS can
-- distinguish this: separate per-command policies already exist.
DROP POLICY IF EXISTS "tenant_backups_update_tenant" ON storage.objects;
CREATE POLICY "tenant_backups_update_tenant"
  ON storage.objects FOR UPDATE
  USING (
    bucket_id = 'tenant-backups'
    AND public.is_tenant_admin(public.storage_path_tenant(name))
  )
  WITH CHECK (
    bucket_id = 'tenant-backups'
    AND public.is_tenant_admin(public.storage_path_tenant(name))
  );
DROP POLICY IF EXISTS "tenant_backups_delete_tenant" ON storage.objects;
CREATE POLICY "tenant_backups_delete_tenant"
  ON storage.objects FOR DELETE
  USING (
    bucket_id = 'tenant-backups'
    AND public.is_tenant_admin(public.storage_path_tenant(name))
  );
-- ── §8 role-RPC ceilings (N-4) ───────────────────────────────────
-- Bodies: assign/set_role/set_user from 036, create/delegate from
-- 020, delegation trigger from 019 — each with only the 087
-- changes marked inline. Ceiling basis tenant_has_permission /
-- user_effective_permission (delegation + per-user grant aware)
-- replaced by user_role_permission (role-derived only).

CREATE OR REPLACE FUNCTION public.assign_tenant_role(
  p_tenant_id UUID,
  p_user_id   UUID,
  p_role_key  TEXT
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_id       UUID;
  v_role_id  UUID;
  v_unheld   TEXT;
BEGIN
  IF NOT (public.is_tenant_admin(p_tenant_id)
          OR public.tenant_has_permission(p_tenant_id, 'roles.assign')) THEN
    RAISE EXCEPTION 'assign_tenant_role: requires roles.assign in tenant %', p_tenant_id;
  END IF;

  -- Ceiling 1: tenant_owner is granted only by a tenant_owner
  -- (platform admins bypass via is_tenant_owner's short-circuit).
  IF p_role_key = 'tenant_owner'
     AND NOT public.is_tenant_owner(p_tenant_id) THEN
    RAISE EXCEPTION 'assign_tenant_role: only a tenant_owner may assign tenant_owner in tenant %',
      p_tenant_id;
  END IF;

  -- Ceiling 2: the role's effective permission set must not exceed the
  -- caller's. Platform admins and tenant_owners bypass (they may
  -- legitimately structure any role).
  IF NOT (public.is_platform_admin()
          OR EXISTS (SELECT 1 FROM public.tenant_memberships tm
                      WHERE tm.tenant_id = p_tenant_id AND tm.user_id = auth.uid()
                        AND tm.is_active AND tm.role = 'tenant_owner')) THEN
    SELECT tr.id INTO v_role_id
      FROM public.tenant_roles tr
     WHERE tr.tenant_id = p_tenant_id
       AND tr.key       = p_role_key
       AND tr.is_active;
    IF v_role_id IS NULL THEN
      RAISE EXCEPTION 'assign_tenant_role: unknown or inactive role key "%" for tenant %',
        p_role_key, p_tenant_id;
    END IF;
    SELECT p.code INTO v_unheld
      FROM public.tenant_role_permissions trp
      JOIN public.permissions p ON p.id = trp.permission_id
     WHERE trp.tenant_role_id = v_role_id
       AND NOT public.user_role_permission(p_tenant_id, auth.uid(), p.code)
     LIMIT 1;
    IF v_unheld IS NOT NULL THEN
      RAISE EXCEPTION 'assign_tenant_role: role "%" grants "%", which you do not hold in tenant %',
        p_role_key, v_unheld, p_tenant_id;
    END IF;
  END IF;

  -- 087 (N-4/N-5): rank protection. Non-owner/non-platform actors
  -- may not mint tenant_admin/tenant_owner, re-role a peer-or-higher
  -- member, assign a role at/above their own rank, or re-role
  -- themselves. Custom-role actors (rank NULL) are bounded by the
  -- code ceiling above plus the admin-mint/peer rules here.
  IF NOT public.is_platform_admin()
     AND NOT public.user_is_tenant_owner(p_tenant_id, auth.uid()) THEN
    IF p_user_id = auth.uid() THEN
      RAISE EXCEPTION 'assign_tenant_role: cannot re-role yourself';
    END IF;
    IF COALESCE(public.tenant_role_rank(p_role_key), 0) >= 90 THEN
      RAISE EXCEPTION 'assign_tenant_role: only a tenant_owner may assign "%"', p_role_key;
    END IF;
    IF EXISTS (SELECT 1 FROM public.tenant_memberships tm
                WHERE tm.tenant_id = p_tenant_id
                  AND tm.user_id   = p_user_id
                  AND COALESCE(public.tenant_role_rank(tm.role), 0) >= 90) THEN
      RAISE EXCEPTION 'assign_tenant_role: cannot re-role a tenant admin/owner';
    END IF;
    IF public.tenant_role_rank(p_role_key) IS NOT NULL
       AND EXISTS (SELECT 1 FROM public.tenant_memberships tm
                    WHERE tm.tenant_id = p_tenant_id
                      AND tm.user_id   = auth.uid()
                      AND tm.is_active
                      AND public.tenant_role_rank(tm.role) IS NOT NULL
                      AND public.tenant_role_rank(p_role_key)
                          >= public.tenant_role_rank(tm.role)) THEN
      RAISE EXCEPTION 'assign_tenant_role: cannot assign a role at or above your own rank';
    END IF;
  END IF;

  -- The role key itself is validated by the 019
  -- tenant_memberships_validate_role trigger; the last-owner
  -- backstop (protect_last_owner) also fires on re-role.
  INSERT INTO public.tenant_memberships (tenant_id, user_id, role, is_active)
  VALUES (p_tenant_id, p_user_id, p_role_key, TRUE)
  ON CONFLICT (user_id, tenant_id)
  DO UPDATE SET role = EXCLUDED.role, is_active = TRUE, updated_at = now()
  RETURNING id INTO v_id;

  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.set_role_permissions(
  p_tenant_role_id UUID,
  p_codes          TEXT[]
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_tenant    UUID;
  v_bad       TEXT;
  v_unheld    TEXT;
  v_remaining INT;
  v_is_owner  BOOLEAN;
BEGIN
  SELECT tr.tenant_id INTO v_tenant
    FROM public.tenant_roles tr
   WHERE tr.id = p_tenant_role_id;
  IF v_tenant IS NULL THEN
    RAISE EXCEPTION 'set_role_permissions: unknown tenant role %', p_tenant_role_id;
  END IF;
  IF NOT (public.is_tenant_admin(v_tenant)
          OR public.tenant_has_permission(v_tenant, 'roles.assign')) THEN
    RAISE EXCEPTION 'set_role_permissions: requires roles.assign in tenant %', v_tenant;
  END IF;

  SELECT EXISTS (
    SELECT 1 FROM public.tenant_memberships tm
     WHERE tm.tenant_id = v_tenant AND tm.user_id = auth.uid()
       AND tm.is_active AND tm.role = 'tenant_owner'
  ) INTO v_is_owner;

  -- 087 (N-4): editing the tenant_owner/tenant_admin role (or a
  -- role at/above the actor's rank) is deny-equivalent against
  -- peers; owner/platform only for admin-rank roles.
  IF NOT public.is_platform_admin() AND NOT v_is_owner THEN
    IF EXISTS (SELECT 1 FROM public.tenant_roles tr
                WHERE tr.id = p_tenant_role_id
                  AND COALESCE(public.tenant_role_rank(tr.key), 0) >= 90) THEN
      RAISE EXCEPTION 'set_role_permissions: only a tenant_owner may edit an admin/owner role';
    END IF;
    IF EXISTS (SELECT 1 FROM public.tenant_roles tr
                JOIN public.tenant_memberships tm
                  ON tm.tenant_id = v_tenant
                 AND tm.user_id   = auth.uid()
                 AND tm.is_active
                WHERE tr.id = p_tenant_role_id
                  AND public.tenant_role_rank(tr.key) IS NOT NULL
                  AND public.tenant_role_rank(tm.role) IS NOT NULL
                  AND public.tenant_role_rank(tr.key)
                      >= public.tenant_role_rank(tm.role)) THEN
      RAISE EXCEPTION 'set_role_permissions: cannot edit a role at or above your own rank';
    END IF;
  END IF;

  SELECT c INTO v_bad
    FROM unnest(COALESCE(p_codes, '{}')) AS c
   WHERE NOT EXISTS (SELECT 1 FROM public.permissions p WHERE p.code = c)
   LIMIT 1;
  IF v_bad IS NOT NULL THEN
    RAISE EXCEPTION 'set_role_permissions: unknown permission code "%"', v_bad;
  END IF;

  -- Ceiling: the resulting grant set must not exceed the caller's own
  -- effective holdings (platform admins and tenant_owners bypass).
  SELECT EXISTS (
    SELECT 1 FROM public.tenant_memberships tm
     WHERE tm.tenant_id = v_tenant AND tm.user_id = auth.uid()
       AND tm.is_active AND tm.role = 'tenant_owner'
  ) INTO v_is_owner;
  IF NOT (public.is_platform_admin() OR v_is_owner) THEN
    SELECT c INTO v_unheld
      FROM unnest(COALESCE(p_codes, '{}')) AS c
     WHERE NOT public.user_role_permission(v_tenant, auth.uid(), c)
     LIMIT 1;
    IF v_unheld IS NOT NULL THEN
      RAISE EXCEPTION 'set_role_permissions: you do not hold permission "%" in tenant %',
        v_unheld, v_tenant;
    END IF;
  END IF;

  DELETE FROM public.tenant_role_permissions trp
   WHERE trp.tenant_role_id = p_tenant_role_id
     AND trp.permission_id NOT IN (
           SELECT p.id FROM public.permissions p WHERE p.code = ANY(COALESCE(p_codes, '{}'))
         );

  INSERT INTO public.tenant_role_permissions (tenant_role_id, permission_id)
  SELECT p_tenant_role_id, p.id
    FROM public.permissions p
   WHERE p.code = ANY(COALESCE(p_codes, '{}'))
  ON CONFLICT (tenant_role_id, permission_id) DO NOTHING;

  -- Safety backstop: at least one ACTIVE tenant role must retain
  -- roles.assign, or nobody could ever manage roles again.
  SELECT COUNT(*) INTO v_remaining
    FROM public.tenant_roles tr
    JOIN public.tenant_role_permissions trp ON trp.tenant_role_id = tr.id
    JOIN public.permissions p               ON p.id = trp.permission_id
   WHERE tr.tenant_id = v_tenant
     AND tr.is_active
     AND p.code = 'roles.assign';
  IF v_remaining = 0 THEN
    RAISE EXCEPTION 'set_role_permissions: refusing to remove the last roles.assign grant in tenant %',
      v_tenant;
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.set_user_permission(
  p_tenant_id UUID,
  p_user_id   UUID,
  p_code      TEXT,
  p_effect    TEXT
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_perm_id UUID;
BEGIN
  IF NOT (public.is_tenant_admin(p_tenant_id)
          OR public.tenant_has_permission(p_tenant_id, 'roles.assign')) THEN
    RAISE EXCEPTION 'set_user_permission: requires roles.assign in tenant %', p_tenant_id;
  END IF;
  IF p_effect IS NOT NULL AND p_effect NOT IN ('grant', 'deny') THEN
    RAISE EXCEPTION 'set_user_permission: p_effect must be ''grant'', ''deny'', or NULL (got "%")', p_effect;
  END IF;

  SELECT p.id INTO v_perm_id
    FROM public.permissions p
   WHERE p.code = p_code;
  IF v_perm_id IS NULL THEN
    RAISE EXCEPTION 'set_user_permission: unknown permission code "%"', p_code;
  END IF;

  -- Ceiling: a grant must not exceed the caller's own effective holdings
  -- (platform admins and tenant_owners bypass). Deny/remove always allowed
  -- for authorized callers (shrinking privilege is safe).
  IF p_effect = 'grant'
     AND NOT public.is_platform_admin()
     AND NOT EXISTS (
           SELECT 1 FROM public.tenant_memberships tm
            WHERE tm.tenant_id = p_tenant_id AND tm.user_id = auth.uid()
              AND tm.is_active AND tm.role = 'tenant_owner')
     AND NOT public.user_role_permission(p_tenant_id, auth.uid(), p_code) THEN
    RAISE EXCEPTION 'set_user_permission: you do not hold permission "%" in tenant %',
      p_code, p_tenant_id;
  END IF;

  -- 087 (N-4): target must be an ACTIVE member (a grant/deny row
  -- for a non-member became effective on later joining); no
  -- self-grant (launders a temporary/role code into a permanent
  -- per-user grant); deny has owner/rank protection.
  IF NOT EXISTS (SELECT 1 FROM public.tenant_memberships tm
                  WHERE tm.tenant_id = p_tenant_id
                    AND tm.user_id   = p_user_id
                    AND tm.is_active) THEN
    RAISE EXCEPTION 'set_user_permission: target % is not an active member of tenant %',
      p_user_id, p_tenant_id;
  END IF;
  IF p_effect = 'grant' AND p_user_id = auth.uid()
     AND NOT public.is_platform_admin()
     AND NOT public.user_is_tenant_owner(p_tenant_id, auth.uid()) THEN
    RAISE EXCEPTION 'set_user_permission: cannot grant yourself a permission';
  END IF;
  IF p_effect = 'deny'
     AND NOT public.is_platform_admin()
     AND p_user_id IS DISTINCT FROM auth.uid() THEN
    IF public.user_is_tenant_owner(p_tenant_id, p_user_id) THEN
      RAISE EXCEPTION 'set_user_permission: cannot deny a tenant_owner';
    END IF;
    IF NOT public.user_is_tenant_owner(p_tenant_id, auth.uid())
       AND EXISTS (SELECT 1 FROM public.tenant_memberships tm
                    WHERE tm.tenant_id = p_tenant_id
                      AND tm.user_id   = p_user_id
                      AND COALESCE(public.tenant_role_rank(tm.role), 0) >= 90) THEN
      RAISE EXCEPTION 'set_user_permission: only a tenant_owner may deny a tenant admin/owner';
    END IF;
    IF EXISTS (SELECT 1
                 FROM public.tenant_memberships tgt
                 JOIN public.tenant_memberships act
                   ON act.tenant_id = p_tenant_id
                  AND act.user_id   = auth.uid()
                  AND act.is_active
                WHERE tgt.tenant_id = p_tenant_id
                  AND tgt.user_id   = p_user_id
                  AND public.tenant_role_rank(tgt.role) IS NOT NULL
                  AND public.tenant_role_rank(act.role) IS NOT NULL
                  AND public.tenant_role_rank(tgt.role)
                      >= public.tenant_role_rank(act.role)) THEN
      RAISE EXCEPTION 'set_user_permission: cannot deny a peer or higher-rank member';
    END IF;
  END IF;

  IF p_effect IS NULL THEN
    DELETE FROM public.user_permissions up
     WHERE up.tenant_id = p_tenant_id
       AND up.user_id   = p_user_id
       AND up.permission_id = v_perm_id;
  ELSE
    INSERT INTO public.user_permissions
      (tenant_id, user_id, permission_id, effect, created_by)
    VALUES
      (p_tenant_id, p_user_id, v_perm_id, p_effect, auth.uid())
    ON CONFLICT (tenant_id, user_id, permission_id)
    DO UPDATE SET effect = EXCLUDED.effect, created_by = EXCLUDED.created_by;
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.create_tenant_role(
  p_tenant_id    UUID,
  p_key          TEXT,
  p_urdu         TEXT,
  p_template_key TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_id           UUID;
  v_display_name TEXT;
  v_template_id  UUID;
BEGIN
  IF NOT (public.is_tenant_admin(p_tenant_id)
          OR public.tenant_has_permission(p_tenant_id, 'roles.assign')) THEN
    RAISE EXCEPTION 'create_tenant_role: requires roles.assign in tenant %', p_tenant_id;
  END IF;
  IF p_key IS NULL OR p_key !~ '^[a-z0-9_]+$' THEN
    RAISE EXCEPTION 'create_tenant_role: p_key must be lowercase alphanumeric/underscore (got "%")', p_key;
  END IF;
  IF p_urdu IS NULL OR btrim(p_urdu) = '' THEN
    RAISE EXCEPTION 'create_tenant_role: p_urdu (Urdu display name) is required';
  END IF;

  IF p_template_key IS NOT NULL THEN
    SELECT r.id, r.display_name INTO v_template_id, v_display_name
      FROM public.roles r
     WHERE r.name = p_template_key;
    IF v_template_id IS NULL THEN
      RAISE EXCEPTION 'create_tenant_role: unknown template key "%"', p_template_key;
    END IF;
  ELSE
    v_display_name := p_key;
  END IF;

  -- 087 (Low): template copy must not copy codes the actor does
  -- not role-hold (owner/platform bypass, as in 036 ceilings).
  IF v_template_id IS NOT NULL
     AND NOT public.is_platform_admin()
     AND NOT public.user_is_tenant_owner(p_tenant_id, auth.uid())
     AND EXISTS (SELECT 1
                   FROM public.role_permissions rp
                   JOIN public.permissions p ON p.id = rp.permission_id
                  WHERE rp.role_id = v_template_id
                    AND NOT public.user_role_permission(
                          p_tenant_id, auth.uid(), p.code)) THEN
    RAISE EXCEPTION 'create_tenant_role: template "%" grants codes you do not hold in tenant %',
      p_template_key, p_tenant_id;
  END IF;

  INSERT INTO public.tenant_roles
    (tenant_id, key, display_name, display_urdu, template_key, created_by)
  VALUES
    (p_tenant_id, p_key, v_display_name, p_urdu, p_template_key, auth.uid())
  ON CONFLICT (tenant_id, key) DO NOTHING
  RETURNING id INTO v_id;

  IF v_id IS NULL THEN
    RAISE EXCEPTION 'create_tenant_role: role key "%" already exists in tenant %', p_key, p_tenant_id;
  END IF;

  IF v_template_id IS NOT NULL THEN
    INSERT INTO public.tenant_role_permissions (tenant_role_id, permission_id)
    SELECT v_id, rp.permission_id
      FROM public.role_permissions rp
     WHERE rp.role_id = v_template_id
    ON CONFLICT (tenant_role_id, permission_id) DO NOTHING;
  END IF;

  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.delegate_permission(
  p_tenant_id   UUID,
  p_delegatee   UUID,
  p_code        TEXT,
  p_scope_type  TEXT DEFAULT 'all',
  p_scope_ref   JSONB DEFAULT '{}',
  p_expires_at  TIMESTAMPTZ DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_id      UUID;
  v_perm_id UUID;
  v_caller  UUID := auth.uid();
BEGIN
  IF v_caller IS NULL THEN
    RAISE EXCEPTION 'delegate_permission: requires an authenticated caller';
  END IF;
  IF NOT (public.is_tenant_admin(p_tenant_id)
          OR public.tenant_has_permission(p_tenant_id, 'roles.assign')) THEN
    RAISE EXCEPTION 'delegate_permission: requires roles.assign in tenant %', p_tenant_id;
  END IF;
  IF p_delegatee = v_caller THEN
    RAISE EXCEPTION 'delegate_permission: cannot delegate to yourself';
  END IF;
  IF p_expires_at IS NOT NULL AND p_expires_at <= now() THEN
    RAISE EXCEPTION 'delegate_permission: p_expires_at must be in the future';
  END IF;

  SELECT p.id INTO v_perm_id
    FROM public.permissions p
   WHERE p.code = p_code;
  IF v_perm_id IS NULL THEN
    RAISE EXCEPTION 'delegate_permission: unknown permission code "%"', p_code;
  END IF;

  -- 087 (N-4): delegatee must be an active member.
  IF NOT EXISTS (SELECT 1 FROM public.tenant_memberships tm
                  WHERE tm.tenant_id = p_tenant_id
                    AND tm.user_id   = p_delegatee
                    AND tm.is_active) THEN
    RAISE EXCEPTION 'delegate_permission: delegatee % is not an active member of tenant %',
      p_delegatee, p_tenant_id;
  END IF;

  -- The caller's own ROLE grant (delegations never chain, and a
  -- per-user grant no longer launders into a delegation; 087).
  -- Platform admins and tenant owners bypass (root authority).
  IF NOT public.is_platform_admin()
     AND NOT public.user_is_tenant_owner(p_tenant_id, v_caller)
     AND NOT public.user_role_permission(p_tenant_id, v_caller, p_code) THEN
    RAISE EXCEPTION 'delegate_permission: you do not effectively hold permission "%" in tenant %',
      p_code, p_tenant_id;
  END IF;

  INSERT INTO public.permission_delegations
    (tenant_id, delegator_id, delegatee_id, permission_id,
     scope_type, scope_ref, starts_at, expires_at, created_by)
  VALUES
    (p_tenant_id, v_caller, p_delegatee, v_perm_id,
     COALESCE(p_scope_type, 'all'), COALESCE(p_scope_ref, '{}'),
     now(), p_expires_at, v_caller)
  ON CONFLICT (tenant_id, delegatee_id, permission_id)
  DO UPDATE SET scope_type  = EXCLUDED.scope_type,
                scope_ref   = EXCLUDED.scope_ref,
                starts_at   = EXCLUDED.starts_at,
                expires_at  = EXCLUDED.expires_at,
                delegator_id = EXCLUDED.delegator_id
  RETURNING id INTO v_id;

  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.delegation_ceiling_check()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_code TEXT;
BEGIN
  IF NEW.delegator_id = NEW.delegatee_id THEN
    RAISE EXCEPTION 'permission_delegations: delegator and delegatee must differ';
  END IF;
  IF NEW.expires_at IS NOT NULL AND NEW.expires_at <= NEW.starts_at THEN
    RAISE EXCEPTION 'permission_delegations: expires_at must be after starts_at';
  END IF;

  SELECT p.code INTO v_code
    FROM public.permissions p
   WHERE p.id = NEW.permission_id;
  IF v_code IS NULL THEN
    RAISE EXCEPTION 'permission_delegations: unknown permission_id %', NEW.permission_id;
  END IF;

  -- (a) delegator authority
  IF NOT (
    public.user_is_tenant_admin(NEW.tenant_id, NEW.delegator_id)
    OR public.user_role_permission(NEW.tenant_id, NEW.delegator_id, 'roles.assign')
  ) THEN
    RAISE EXCEPTION 'permission_delegations: delegator % lacks roles.assign (or owner/admin) in tenant %',
      NEW.delegator_id, NEW.tenant_id;
  END IF;

  -- (b) delegator must effectively hold the delegated code (no chaining)
  IF NOT public.user_is_tenant_owner(NEW.tenant_id, NEW.delegator_id)
     AND NOT EXISTS (SELECT 1 FROM public.platform_admins pa
                      WHERE pa.user_id = NEW.delegator_id)
     AND NOT EXISTS (SELECT 1 FROM public.super_admins sa
                      WHERE sa.user_id = NEW.delegator_id)
     AND NOT public.user_role_permission(NEW.tenant_id, NEW.delegator_id, v_code) THEN
    RAISE EXCEPTION 'permission_delegations: delegator % does not effectively hold permission "%" in tenant %',
      NEW.delegator_id, v_code, NEW.tenant_id;
  END IF;

  -- delegatee must belong to the tenant
  IF NOT EXISTS (
    SELECT 1 FROM public.tenant_memberships tm
     WHERE tm.tenant_id = NEW.tenant_id
       AND tm.user_id   = NEW.delegatee_id
       AND tm.is_active
  ) THEN
    RAISE EXCEPTION 'permission_delegations: delegatee % is not a member of tenant %',
      NEW.delegatee_id, NEW.tenant_id;
  END IF;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.assign_tenant_role(UUID, UUID, TEXT)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.assign_tenant_role(UUID, UUID, TEXT)
  TO authenticated;
REVOKE ALL ON FUNCTION public.set_role_permissions(UUID, TEXT[])
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_role_permissions(UUID, TEXT[])
  TO authenticated;
REVOKE ALL ON FUNCTION public.set_user_permission(UUID, UUID, TEXT, TEXT)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_user_permission(UUID, UUID, TEXT, TEXT)
  TO authenticated;
REVOKE ALL ON FUNCTION public.create_tenant_role(UUID, TEXT, TEXT, TEXT)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_tenant_role(UUID, TEXT, TEXT, TEXT)
  TO authenticated;
REVOKE ALL ON FUNCTION
  public.delegate_permission(UUID, UUID, TEXT, TEXT, JSONB, TIMESTAMPTZ)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  public.delegate_permission(UUID, UUID, TEXT, TEXT, JSONB, TIMESTAMPTZ)
  TO authenticated;
REVOKE ALL ON FUNCTION public.delegation_ceiling_check()
  FROM PUBLIC, anon, authenticated;

-- ── §9 log_audit (043 body + 087 marking/reserved actions) ───────
-- Client calls it (license_repository); actor already forced to
-- auth.uid() and tenant entries already require own-tenant admin.
CREATE OR REPLACE FUNCTION public.log_audit(
  p_tenant_id UUID,
  p_action    TEXT,
  p_entity    TEXT,
  p_entity_id TEXT,
  p_old       JSONB,
  p_new       JSONB,
  p_metadata  JSONB
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_id UUID;
BEGIN
  -- Action format allow-list: namespaced, lowercase, bounded.
  IF p_action IS NULL
     OR p_action !~ '^[a-z0-9][a-z0-9._-]{1,63}$' THEN
    RAISE EXCEPTION 'log_audit: action must match ^[a-z0-9][a-z0-9._-]{1,63}$';
  END IF;

  IF p_entity IS NOT NULL AND char_length(p_entity) > 128 THEN
    RAISE EXCEPTION 'log_audit: entity too long (max 128)';
  END IF;
  IF p_entity_id IS NOT NULL AND char_length(p_entity_id) > 256 THEN
    RAISE EXCEPTION 'log_audit: entity_id too long (max 256)';
  END IF;

  -- 64KB caps: truncate with a marker so the audit row survives.
  IF p_new IS NOT NULL AND octet_length(p_new::text) > 65536 THEN
    p_new := jsonb_build_object('_truncated', TRUE,
                               '_bytes', octet_length(p_new::text));
  END IF;
  IF p_old IS NOT NULL AND octet_length(p_old::text) > 65536 THEN
    p_old := jsonb_build_object('_truncated', TRUE,
                               '_bytes', octet_length(p_old::text));
  END IF;
  IF p_metadata IS NOT NULL AND octet_length(p_metadata::text) > 65536 THEN
    p_metadata := jsonb_build_object('_truncated', TRUE,
                                    '_bytes', octet_length(p_metadata::text));
  END IF;

  IF p_tenant_id IS NULL THEN
    IF NOT public.is_platform_admin() THEN
      RAISE EXCEPTION 'log_audit: platform-level entries require a platform admin';
    END IF;
  ELSIF NOT public.is_tenant_admin(p_tenant_id) THEN
    RAISE EXCEPTION 'log_audit: tenant entries require a tenant admin/owner of %', p_tenant_id;
  END IF;

  -- 087 (Low): client-RPC rows are marked as such (a tenant admin
  -- could previously forge entries indistinguishable from system
  -- audit rows), and reserved system action namespaces are
  -- platform-only. Client use (license.revoked/extended) unaffected.
  IF NOT public.is_platform_admin()
     AND (p_action LIKE 'tenant.status.%'
          OR p_action LIKE 'platform.%'
          OR p_action LIKE 'system.%') THEN
    RAISE EXCEPTION 'log_audit: action "%" is reserved', p_action;
  END IF;
  p_metadata := COALESCE(p_metadata, '{}'::jsonb)
                || jsonb_build_object('source', 'client_rpc');

  INSERT INTO public.audit_logs
    (tenant_id, user_id, action, entity, entity_id, old_data, new_data, metadata)
  VALUES
    (p_tenant_id, auth.uid(), p_action, p_entity, p_entity_id, p_old, p_new, p_metadata)
  RETURNING id INTO v_id;

  RETURN v_id;
END;
$$;REVOKE ALL ON FUNCTION
  public.log_audit(UUID, TEXT, TEXT, TEXT, JSONB, JSONB, JSONB)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  public.log_audit(UUID, TEXT, TEXT, TEXT, JSONB, JSONB, JSONB)
  TO authenticated;

-- ── §10 finance approved_by server stamp (SEC-M16 residual) ──────
-- 034 stamped only draft→approved on expenses/income/refunds.
-- approved_by stayed forgeable on INSERT, on non-status UPDATE,
-- and on invoices/discounts/scholarships/transactions. One generic
-- trigger on every public table carrying approved_by + status:
--   INSERT (JWT caller): approved-like status → stamp auth.uid(),
--     otherwise NULL (client value ignored).
--   UPDATE: transition INTO approved-like → stamp auth.uid();
--     any other approved_by change → revert to OLD.
--   No JWT (service_role/seeds/posting triggers): untouched.
CREATE OR REPLACE FUNCTION public.stamp_approved_by()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NULL THEN
    RETURN NEW;
  END IF;
  IF TG_OP = 'INSERT' THEN
    IF NEW.status IN ('approved', 'applied', 'active', 'posted') THEN
      NEW.approved_by := auth.uid();
    ELSE
      NEW.approved_by := NULL;
    END IF;
  ELSIF NEW.status IS DISTINCT FROM OLD.status
        AND NEW.status IN ('approved', 'applied', 'active', 'posted') THEN
    NEW.approved_by := auth.uid();
  ELSIF NEW.approved_by IS DISTINCT FROM OLD.approved_by THEN
    NEW.approved_by := OLD.approved_by;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.stamp_approved_by()
  FROM PUBLIC, anon, authenticated;

DO $$
DECLARE
  r RECORD;
BEGIN
  FOR r IN
    SELECT c.table_name
      FROM information_schema.columns c
     WHERE c.table_schema = 'public'
       AND c.column_name = 'approved_by'
       AND EXISTS (SELECT 1 FROM information_schema.columns s
                    WHERE s.table_schema = 'public'
                      AND s.table_name = c.table_name
                      AND s.column_name = 'status')
  LOOP
    EXECUTE format(
      'DROP TRIGGER IF EXISTS stamp_approved_by_trg ON public.%I',
      r.table_name);
    EXECUTE format(
      'CREATE TRIGGER stamp_approved_by_trg '
      'BEFORE INSERT OR UPDATE ON public.%I '
      'FOR EACH ROW EXECUTE FUNCTION public.stamp_approved_by()',
      r.table_name);
    RAISE NOTICE '087: stamp_approved_by trigger on %', r.table_name;
  END LOOP;
END $$;

-- ── §12 logo_url anchored own-prefix (080 guard body) ────────────
CREATE OR REPLACE FUNCTION public.tenants_column_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  -- Seeds / service_role automations run without a JWT.
  IF auth.uid() IS NULL THEN
    RETURN NEW;
  END IF;

  -- Platform admins: no column restrictions (001's policy already
  -- gates the row).
  IF public.is_platform_admin() THEN
    RETURN NEW;
  END IF;

  -- Any other tenant-caller write needs settings.update (the RLS
  -- policy checks this too; the trigger is the backstop).
  IF NOT public.tenant_has_permission(OLD.id, 'settings.update') THEN
    RAISE EXCEPTION 'tenants: requires settings.update in tenant %', OLD.id;
  END IF;

  -- logo_url: only the tenant's own storage logo (087: anchored
  -- regex; the old LIKE substring let an external URL containing
  -- 'tenant-logos/<id>/' pass). Public-URL form (upload-image /
  -- getPublicUrl) or bare storage path.
  IF NEW.logo_url IS DISTINCT FROM OLD.logo_url THEN
    IF NEW.logo_url IS NOT NULL AND btrim(NEW.logo_url) <> ''
       AND NEW.logo_url !~ ('^https://[^/]+/storage/v1/object/public/tenant-logos/'
                            || OLD.id::text
                            || '/logo\.(png|jpg|webp)(\?.*)?$')
       AND NEW.logo_url !~ ('^' || OLD.id::text
                            || '/logo\.(png|jpg|webp)$') THEN
      RAISE EXCEPTION 'tenants: logo_url must point at this tenant''s own logo storage prefix';
    END IF;
  END IF;

  -- Strict allow-list (080, SEC-H1): RAISE if ANY column outside
  -- the list differs. to_jsonb comparison means columns added by
  -- future migrations are platform-only until listed here.
  -- updated_at is exempt (set_updated_at maintenance trigger).
  IF EXISTS (
    SELECT 1
      FROM jsonb_each(to_jsonb(NEW)) AS n(key, value)
      JOIN jsonb_each(to_jsonb(OLD)) AS o(key, value) ON o.key = n.key
     WHERE n.value IS DISTINCT FROM o.value
       AND n.key NOT IN (
             'name', 'name_urdu', 'address', 'city', 'district',
             'province', 'country', 'phone', 'email', 'website',
             'principal_name', 'use_logo_on_reports', 'logo_url',
             'updated_at'
           )
  ) THEN
    RAISE EXCEPTION 'tenants: only a platform admin may change status, suspension, license, code, slug, registration, broadcast, or favicon fields';
  END IF;

  RETURN NEW;
END;
$$;REVOKE ALL ON FUNCTION public.tenants_column_guard()
  FROM PUBLIC, anon, authenticated;

-- ── §13 announcements.send seed (once, mirrors notifications) ────
-- sync_required_permission maps announcements → announcements.send
-- (032/034/076/081) but the code was never seeded, so announcement
-- sync always failed the permission check. Seed exactly once via
-- the 084 ledger; grants copy notifications.send holders (global
-- template roles + per-tenant roles). Re-runs are no-ops and
-- cannot re-grant a code a tenant later removes.
DO $$
DECLARE
  v_rows INT;
BEGIN
  INSERT INTO public.permission_seed_ledger (code, seeded_by)
  VALUES ('announcements.send', '087_wave_e_security')
  ON CONFLICT (code) DO NOTHING;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows = 0 THEN
    RETURN;
  END IF;

  INSERT INTO public.permissions
    (code, name, module, description, label_urdu, category_urdu,
     sort_order)
  VALUES
    ('announcements.send', 'Send announcements', 'notifications',
     'Create and send tenant announcements (sync whitelist code; '
     'mirrors notifications.send)',
     'اعلان بھیجنا', 'اعلانات', 3)
  ON CONFLICT (code) DO NOTHING;

  INSERT INTO public.role_permissions (role_id, permission_id)
  SELECT rp.role_id, p.id
    FROM public.role_permissions rp
    JOIN public.permissions src ON src.id = rp.permission_id
    CROSS JOIN public.permissions p
   WHERE src.code = 'notifications.send'
     AND p.code   = 'announcements.send'
  ON CONFLICT (role_id, permission_id) DO NOTHING;

  INSERT INTO public.tenant_role_permissions
    (tenant_role_id, permission_id)
  SELECT trp.tenant_role_id, p.id
    FROM public.tenant_role_permissions trp
    JOIN public.permissions src ON src.id = trp.permission_id
    CROSS JOIN public.permissions p
   WHERE src.code = 'notifications.send'
     AND p.code   = 'announcements.send'
  ON CONFLICT (tenant_role_id, permission_id) DO NOTHING;
END $$;

-- ── §11 composite tenant FKs (SEC-M14 residual) ──────────────────
-- Discovers every single-column FK (col -> ref.id) where BOTH
-- tables carry tenant_id, and adds:
--   * UNIQUE (id, tenant_id) anchor on the referenced table
--     (id is already unique, so this cannot fail on data), and
--   * FK (col, tenant_id) -> ref (id, tenant_id) NOT VALID.
-- NOT VALID: existing rows are not checked (dirty legacy rows
-- cannot fail this migration) but every new INSERT/UPDATE is
-- enforced immediately. After staging data is verified clean,
-- validate each with:
--   ALTER TABLE public.<t> VALIDATE CONSTRAINT fk_<t>_<col>_tenant;
-- (find them via pg_constraint WHERE NOT convalidated).
-- Skipped, with NOTICE: referenced tenant_id nullable (a global/
-- platform row could legitimately be referenced cross-tenant),
-- or a composite FK on the same columns already exists (067-078
-- modules). ON DELETE/UPDATE default NO ACTION: the existing
-- single-column FK keeps its CASCADE/SET NULL behaviour; NO
-- ACTION is checked after cascades settle, and a SET NULL child
-- passes MATCH SIMPLE, so delete semantics are unchanged.
DO $$
DECLARE
  r RECORD;
  v_anchor TEXT;
  v_fk     TEXT;
BEGIN
  FOR r IN
    SELECT DISTINCT
           src.relname  AS src_table,
           att.attname  AS src_col,
           ref.relname  AS ref_table,
           ref_tenant.attnotnull AS ref_tenant_notnull
      FROM pg_constraint con
      JOIN pg_class src ON src.oid = con.conrelid
      JOIN pg_class ref ON ref.oid = con.confrelid
      JOIN pg_namespace ns ON ns.oid = src.relnamespace
      JOIN pg_attribute att
        ON att.attrelid = con.conrelid
       AND att.attnum   = con.conkey[1]
      JOIN pg_attribute ref_tenant
        ON ref_tenant.attrelid = con.confrelid
       AND ref_tenant.attname  = 'tenant_id'
      JOIN pg_attribute ref_id
        ON ref_id.attrelid = con.confrelid
       AND ref_id.attnum   = con.confkey[1]
       AND ref_id.attname  = 'id'
     WHERE con.contype = 'f'
       AND ns.nspname  = 'public'
       AND array_length(con.conkey, 1) = 1
       AND EXISTS (SELECT 1 FROM pg_attribute a
                    WHERE a.attrelid = con.conrelid
                      AND a.attname  = 'tenant_id')
       AND NOT EXISTS (
             SELECT 1 FROM pg_constraint c2
              WHERE c2.conrelid  = con.conrelid
                AND c2.confrelid = con.confrelid
                AND c2.contype   = 'f'
                AND array_length(c2.conkey, 1) = 2
                AND c2.conkey @> con.conkey
           )
  LOOP
    IF NOT r.ref_tenant_notnull THEN
      RAISE NOTICE '087 FK skip %.% -> %: referenced tenant_id '
        'is nullable', r.src_table, r.src_col, r.ref_table;
      CONTINUE;
    END IF;

    v_anchor := left('ux_' || r.ref_table || '_id_tenant', 63);
    -- Skip if the anchor already exists in ANY form: earlier chain
    -- migrations created some anchors as plain UNIQUE INDEXes (no
    -- pg_constraint row), so a constraint-only check collided with
    -- 'relation ux_students_id_tenant already exists' on staging.
    -- Also skip when any other non-partial unique index/constraint
    -- on exactly (id, tenant_id) exists — the composite FK below
    -- can reference it directly.
    IF NOT EXISTS (SELECT 1 FROM pg_class c
                     JOIN pg_namespace n ON n.oid = c.relnamespace
                    WHERE n.nspname = 'public'
                      AND c.relname = v_anchor)
       AND NOT EXISTS (
             SELECT 1 FROM pg_index i
              WHERE i.indrelid = ('public.' || r.ref_table)::regclass
                AND i.indisunique
                AND i.indpred IS NULL
                AND i.indnatts = 2
                -- indkey is int2vector; attnum is int2. Cast BOTH
                -- sides to int[] or PG raises integer[] @> smallint[].
                AND string_to_array(i.indkey::text, ' ')::int[]
                    @> ARRAY[
                      (SELECT attnum::int FROM pg_attribute
                        WHERE attrelid = i.indrelid
                          AND attname = 'id'),
                      (SELECT attnum::int FROM pg_attribute
                        WHERE attrelid = i.indrelid
                          AND attname = 'tenant_id')]
           ) THEN
      EXECUTE format(
        'ALTER TABLE public.%I ADD CONSTRAINT %I '
        'UNIQUE (id, tenant_id)', r.ref_table, v_anchor);
    END IF;

    v_fk := left('fk_' || r.src_table || '_' || r.src_col
                 || '_tenant', 63);
    IF NOT EXISTS (SELECT 1 FROM pg_constraint
                    WHERE conrelid = ('public.' || r.src_table)::regclass
                      AND conname  = v_fk)
       AND NOT EXISTS (SELECT 1 FROM pg_class c
                         JOIN pg_namespace n
                           ON n.oid = c.relnamespace
                        WHERE n.nspname = 'public'
                          AND c.relname = v_fk) THEN
      EXECUTE format(
        'ALTER TABLE public.%I ADD CONSTRAINT %I '
        'FOREIGN KEY (%I, tenant_id) '
        'REFERENCES public.%I (id, tenant_id) NOT VALID',
        r.src_table, v_fk, r.src_col, r.ref_table);
      RAISE NOTICE '087 FK added %.% -> % (NOT VALID)',
        r.src_table, r.src_col, r.ref_table;
    END IF;
  END LOOP;
END $$;

-- ── §4 anon sweep + search_path pinning ──────────────────────────
-- The two unauthenticated write RPCs first, explicitly:
-- provision_role_templates is service_role-only (021; called by
-- provision-tenant edge fn), ensure_member_scope_rows is
-- trigger/migration-only (022). Neither needs anon/authenticated.
REVOKE ALL ON FUNCTION public.provision_role_templates(UUID)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.provision_role_templates(UUID)
  TO service_role;
REVOKE ALL ON FUNCTION public.ensure_member_scope_rows(UUID, UUID)
  FROM PUBLIC, anon, authenticated;

-- Sweep: every other public SECURITY DEFINER function loses anon
-- + PUBLIC EXECUTE (Supabase default ACL grants anon explicitly,
-- so REVOKE PUBLIC alone never closed this). Authenticated access
-- is preserved exactly where it exists today, EXCEPT internal/
-- oracle functions (never re-granted) and trigger functions
-- (fire regardless of caller EXECUTE; 080 precedent).
-- Kept anon-executable (policy helpers, auth.uid()-bound, false
-- for anon; revoking breaks anon policy evaluation with 42501):
--   is_platform_admin, is_super_admin, is_tenant_member,
--   is_tenant_admin, tenant_has_permission, scope_allows,
--   result_class_id, is_guardian_of, announcement_audience_allows,
--   storage_path_tenant, storage_photo_student_id,
--   check_tenant_access.
DO $$
DECLARE
  r RECORD;
  v_had_authenticated BOOLEAN;
BEGIN
  FOR r IN
    SELECT p.oid,
           p.proname,
           pg_get_function_identity_arguments(p.oid) AS args,
           (p.prorettype = 'pg_catalog.trigger'::regtype) AS is_trigger
      FROM pg_proc p
      JOIN pg_namespace ns ON ns.oid = p.pronamespace
     WHERE ns.nspname = 'public'
       AND p.prosecdef
       AND p.proname NOT IN (
             'is_platform_admin', 'is_super_admin',
             'is_tenant_member', 'is_tenant_admin',
             'tenant_has_permission', 'scope_allows',
             'result_class_id', 'is_guardian_of',
             'announcement_audience_allows', 'storage_path_tenant',
             'storage_photo_student_id', 'check_tenant_access')
  LOOP
    v_had_authenticated :=
      has_function_privilege('authenticated', r.oid, 'EXECUTE');
    EXECUTE format('REVOKE EXECUTE ON FUNCTION public.%I(%s) '
                   'FROM PUBLIC, anon', r.proname, r.args);
    IF v_had_authenticated AND NOT r.is_trigger
       AND r.proname NOT IN (
             -- internal / oracle / service-only: never re-grant
             'user_effective_permission', 'user_code_denied',
             'user_is_tenant_admin', 'user_role_permission',
             'user_is_tenant_owner', 'session_aal_satisfied',
             'caller_must_change_password', 'tenant_is_active',
             'enforce_tenant_active', 'ensure_member_scope_rows',
             'provision_role_templates', 'seed_permission_once',
             'sync_applied_ops_hygiene', 'audit_retention',
             'mint_fee_receipt', 'mint_student_roll_no',
             'attendance_unique_violation_conflict',
             'student_unique_violation_conflict', 'sync_scope_ok',
             'finance_recalc_invoice',
             'finance_refresh_invoice_status', 'tenant_set_status')
    THEN
      EXECUTE format('GRANT EXECUTE ON FUNCTION public.%I(%s) '
                     'TO authenticated', r.proname, r.args);
    END IF;
  END LOOP;

  -- Pin search_path on legacy definer functions that lack it
  -- (chain-defined functions already pin; this catches preamble
  -- helpers). Bodies referencing public objects unqualified keep
  -- working; qualified references are unaffected.
  FOR r IN
    SELECT p.proname,
           pg_get_function_identity_arguments(p.oid) AS args
      FROM pg_proc p
      JOIN pg_namespace ns ON ns.oid = p.pronamespace
     WHERE ns.nspname = 'public'
       AND p.prosecdef
       AND NOT EXISTS (
             SELECT 1 FROM unnest(COALESCE(p.proconfig, '{}')) cfg
              WHERE cfg LIKE 'search_path=%')
  LOOP
    EXECUTE format('ALTER FUNCTION public.%I(%s) '
                   'SET search_path = public', r.proname, r.args);
    RAISE NOTICE '087: pinned search_path on %(%)',
      r.proname, r.args;
  END LOOP;
END $$;

-- ── ledger ───────────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version)
VALUES ('087_wave_e_security')
ON CONFLICT DO NOTHING;

COMMIT;
