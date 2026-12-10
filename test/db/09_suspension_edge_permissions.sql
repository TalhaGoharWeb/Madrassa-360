-- ═══════════════════════════════════════════════════════════════════
-- 09_suspension_edge_permissions.sql — REG-P1-008 + REG-P3-027
--
-- Asserts the 055 fix for the suspension bypass via Edge Functions:
--   (a) user_effective_permission() returns FALSE for members of a
--       suspended tenant — both the role-grant branch and the explicit
--       per-user grant branch (the RPC is what the edge layer calls
--       as service_role via guard.ts hasEffectivePermission).
--   (b) same for an EXPIRED tenant (status active, expires_at past —
--       tenant_is_active() covers both).
--   (c) positive controls: the same grants still return TRUE in an
--       active tenant.
--   (d) platform-admin bypass preserved: tenant_has_permission()
--       still returns TRUE for a platform admin in a suspended tenant
--       (is_platform_admin() short-circuit, 049), while a suspended
--       tenant's member gets FALSE.
--   (e) delegation ceiling in a suspended tenant: the 019 trigger
--       calls user_effective_permission(), so delegating inside a
--       suspended tenant must raise.
--   (f) REG-P3-027 trigger: tenant_roles rows for the system keys
--       tenant_owner / tenant_admin cannot be renamed (either
--       direction), deactivated, or deleted; template keys stay
--       editable and display edits on system rows stay allowed.
--
-- NOTE on roles: user_effective_permission() is SECURITY DEFINER and
-- its direct EXECUTE was revoked from authenticated by 031 — the live
-- callers are service_role (edge functions) and SECURITY DEFINER
-- internals. The (a)–(c) calls below therefore run as the superuser
-- connection, exercising the same function body the edge path runs.
-- (d) runs as ROLE authenticated with request.jwt.claims set, exactly
-- as PostgREST would, because tenant_has_permission() reads auth.uid().
--
-- RUN: psql "<staging-direct-url>" -v ON_ERROR_STOP=1 -f test/db/09_suspension_edge_permissions.sql
--      Wrapped in a transaction, rolled back at the end.
-- ═══════════════════════════════════════════════════════════════════

BEGIN;

-- ── fixtures (as superuser; RLS bypassed) ──────────────────────────
INSERT INTO auth.users (id, aud, role, email, encrypted_password,
                       email_confirmed_at, created_at, updated_at,
                       raw_app_meta_data, raw_user_meta_data, is_super_admin)
VALUES
  ('a9010101-0101-4101-8101-a90101010101', 'authenticated', 'authenticated',
   'susp-owner-active@example.com', 'dummy', now(), now(), now(), '{}', '{}', false),
  ('a9020202-0202-4202-8202-a90202020202', 'authenticated', 'authenticated',
   'susp-owner-suspended@example.com', 'dummy', now(), now(), now(), '{}', '{}', false),
  ('a9030303-0303-4303-8303-a90303030303', 'authenticated', 'authenticated',
   'susp-member-suspended@example.com', 'dummy', now(), now(), now(), '{}', '{}', false),
  ('a9040404-0404-4404-8404-a90404040404', 'authenticated', 'authenticated',
   'susp-member-active@example.com', 'dummy', now(), now(), now(), '{}', '{}', false),
  ('a9050505-0505-4505-8505-a90505050505', 'authenticated', 'authenticated',
   'susp-platform-admin@example.com', 'dummy', now(), now(), now(), '{}', '{}', false)
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.tenants (id, name, slug, status, expires_at) VALUES
  ('b1010101-0101-4101-8101-b10101010101', 'Susp Test Active', 'susp-test-active', 'active', NULL),
  ('b1020202-0202-4202-8202-b10202020202', 'Susp Test Suspended', 'susp-test-suspended', 'suspended', NULL),
  ('b1030303-0303-4303-8303-b10303030303', 'Susp Test Expired', 'susp-test-expired', 'active', now() - interval '1 day')
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.platform_admins (user_id, role) VALUES
  ('a9050505-0505-4505-8505-a90505050505', 'platform_owner')
ON CONFLICT (user_id) DO UPDATE SET role = EXCLUDED.role;

-- Permissions the test needs (seeded by 005; re-assert for robustness).
INSERT INTO public.permissions (code, name, module) VALUES
  ('users.view', 'View Users', 'users'),
  ('roles.assign', 'Assign Roles', 'roles')
ON CONFLICT (code) DO NOTHING;

-- Role catalog rows: tenant_owner + teacher in each tenant, plus an
-- unassigned template key (librarian) in the suspended tenant for the
-- rename positive control.
INSERT INTO public.tenant_roles (tenant_id, key, display_name, display_urdu, is_active) VALUES
  ('b1010101-0101-4101-8101-b10101010101', 'tenant_owner', 'Owner', 'مالک', true),
  ('b1010101-0101-4101-8101-b10101010101', 'teacher', 'Teacher', 'استاد', true),
  ('b1020202-0202-4202-8202-b10202020202', 'tenant_owner', 'Owner', 'مالک', true),
  ('b1020202-0202-4202-8202-b10202020202', 'teacher', 'Teacher', 'استاد', true),
  ('b1020202-0202-4202-8202-b10202020202', 'librarian', 'Librarian', 'کتب خانہ', true),
  ('b1030303-0303-4303-8303-b10303030303', 'tenant_owner', 'Owner', 'مالک', true)
ON CONFLICT (tenant_id, key) DO NOTHING;

-- Owner role grants users.view in every tenant.
INSERT INTO public.tenant_role_permissions (tenant_role_id, permission_id)
SELECT tr.id, p.id
  FROM public.tenant_roles tr
  JOIN public.permissions p ON p.code = 'users.view'
 WHERE tr.key = 'tenant_owner'
   AND tr.tenant_id IN ('b1010101-0101-4101-8101-b10101010101',
                        'b1020202-0202-4202-8202-b10202020202',
                        'b1030303-0303-4303-8303-b10303030303')
ON CONFLICT DO NOTHING;

-- Memberships (validate trigger requires the role key to be an active
-- tenant_roles row — inserted above).
INSERT INTO public.tenant_memberships (tenant_id, user_id, role, is_active) VALUES
  ('b1010101-0101-4101-8101-b10101010101', 'a9010101-0101-4101-8101-a90101010101', 'tenant_owner', true),
  ('b1020202-0202-4202-8202-b10202020202', 'a9020202-0202-4202-8202-a90202020202', 'tenant_owner', true),
  ('b1020202-0202-4202-8202-b10202020202', 'a9030303-0303-4303-8303-a90303030303', 'teacher', true),
  ('b1010101-0101-4101-8101-b10101010101', 'a9040404-0404-4404-8404-a90404040404', 'teacher', true),
  -- Same user is ALSO the owner of the expired tenant, so (b) tests the
  -- expires_at predicate against a real role grant (not a non-member).
  ('b1030303-0303-4303-8303-b10303030303', 'a9040404-0404-4404-8404-a90404040404', 'tenant_owner', true)
ON CONFLICT (user_id, tenant_id) DO UPDATE SET role = EXCLUDED.role, is_active = true;

-- Explicit per-user grants: suspended member (branch b) + active member
-- (positive control). Neither holds users.view via their teacher role.
INSERT INTO public.user_permissions (tenant_id, user_id, permission_id, effect)
SELECT t.tenant_id, t.user_id, p.id, 'grant'
  FROM (VALUES
    ('b1020202-0202-4202-8202-b10202020202', 'a9030303-0303-4303-8303-a90303030303'),
    ('b1010101-0101-4101-8101-b10101010101', 'a9040404-0404-4404-8404-a90404040404')
  ) AS t(tenant_id, user_id)
  JOIN public.permissions p ON p.code = 'users.view'
ON CONFLICT (tenant_id, user_id, permission_id) DO UPDATE SET effect = 'grant';

DO $$
DECLARE
  v_055_deployed BOOLEAN;
  v_trigger_deployed BOOLEAN;
  v_perm_view UUID;
BEGIN
  -- 055 is deployed iff user_effective_permission() consults
  -- tenant_is_active(). Without it every assertion below would fail
  -- for the wrong reason — SKIP instead.
  SELECT pg_get_functiondef(
           'public.user_effective_permission(uuid,uuid,text)'::regprocedure)
         LIKE '%tenant_is_active%'
    INTO v_055_deployed;
  IF NOT COALESCE(v_055_deployed, FALSE) THEN
    RAISE NOTICE 'SKIP: 055 user_effective_permission tenant-active check not deployed';
    RETURN;
  END IF;

  SELECT p.id INTO v_perm_view FROM public.permissions p WHERE p.code = 'users.view';

  -- ── (a) suspended tenant: role grant AND explicit grant both dead ──
  IF public.user_effective_permission(
       'b1020202-0202-4202-8202-b10202020202',
       'a9020202-0202-4202-8202-a90202020202', 'users.view') THEN
    RAISE EXCEPTION 'FAIL (a1): suspended tenant owner still holds users.view via role grant';
  END IF;
  RAISE NOTICE 'PASS (a1): suspended tenant owner gets no role grant';
  IF public.user_effective_permission(
       'b1020202-0202-4202-8202-b10202020202',
       'a9030303-0303-4303-8303-a90303030303', 'users.view') THEN
    RAISE EXCEPTION 'FAIL (a2): suspended tenant member still holds users.view via explicit grant';
  END IF;
  RAISE NOTICE 'PASS (a2): suspended tenant member gets no explicit grant';

  -- ── (b) expired tenant (active status, expires_at past) ──
  -- a904 IS the expired tenant's owner via role grant; the grant must
  -- still be dead because tenant_is_active() fails on expires_at.
  IF public.user_effective_permission(
       'b1030303-0303-4303-8303-b10303030303',
       'a9040404-0404-4404-8404-a90404040404', 'users.view') THEN
    RAISE EXCEPTION 'FAIL (b): expired tenant owner still holds users.view via role grant';
  END IF;
  RAISE NOTICE 'PASS (b): expired tenant owner gets no role grant';

  -- ── (c) positive controls: active tenant still grants ──
  IF NOT public.user_effective_permission(
       'b1010101-0101-4101-8101-b10101010101',
       'a9010101-0101-4101-8101-a90101010101', 'users.view') THEN
    RAISE EXCEPTION 'FAIL (c1): active tenant owner lost users.view via role grant';
  END IF;
  RAISE NOTICE 'PASS (c1): active tenant owner keeps role grant';
  IF NOT public.user_effective_permission(
       'b1010101-0101-4101-8101-b10101010101',
       'a9040404-0404-4404-8404-a90404040404', 'users.view') THEN
    RAISE EXCEPTION 'FAIL (c2): active tenant member lost users.view via explicit grant';
  END IF;
  RAISE NOTICE 'PASS (c2): active tenant member keeps explicit grant';

  -- ── (d) platform-admin bypass preserved (tenant_has_permission) ──
  -- As the platform admin, in the SUSPENDED tenant: still TRUE.
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', 'a9050505-0505-4505-8505-a90505050505',
                       'role', 'authenticated')::text, true);
  IF NOT public.tenant_has_permission(
       'b1020202-0202-4202-8202-b10202020202', 'users.view') THEN
    RAISE EXCEPTION 'FAIL (d1): platform admin lost access in suspended tenant (bypass broken)';
  END IF;
  RAISE NOTICE 'PASS (d1): platform admin bypass preserved in suspended tenant';
  -- As the suspended tenant's member: FALSE.
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', 'a9030303-0303-4303-8303-a90303030303',
                       'role', 'authenticated')::text, true);
  IF public.tenant_has_permission(
       'b1020202-0202-4202-8202-b10202020202', 'users.view') THEN
    RAISE EXCEPTION 'FAIL (d2): suspended tenant member still has permission via tenant_has_permission';
  END IF;
  RAISE NOTICE 'PASS (d2): suspended tenant member denied via tenant_has_permission';
  RESET ROLE;

  -- ── (e) delegation ceiling in a suspended tenant must raise ──
  BEGIN
    INSERT INTO public.permission_delegations
      (tenant_id, delegator_id, delegatee_id, permission_id, scope_type, scope_ref)
    VALUES
      ('b1020202-0202-4202-8202-b10202020202',
       'a9020202-0202-4202-8202-a90202020202',
       'a9030303-0303-4303-8303-a90303030303',
       v_perm_view, 'all', '{}');
    RAISE EXCEPTION 'FAIL (e): delegation inside suspended tenant was allowed';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL (e)%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS (e): delegation inside suspended tenant blocked: %', SQLERRM;
  END;

  -- ── (f) REG-P3-027 system-key protection trigger ──
  SELECT EXISTS (SELECT 1 FROM pg_trigger t
                  JOIN pg_class c ON c.oid = t.tgrelid
                 WHERE t.tgname = 'tenant_roles_protect_system_keys'
                   AND c.relname = 'tenant_roles'
                   AND c.relnamespace = 'public'::regnamespace)
    INTO v_trigger_deployed;
  IF NOT v_trigger_deployed THEN
    RAISE NOTICE 'SKIP (f): tenant_roles_protect_system_keys not deployed — 055 trigger pending';
    RETURN;
  END IF;

  -- (f1) renaming the owner key must raise.
  BEGIN
    UPDATE public.tenant_roles SET key = 'tenant_boss'
     WHERE tenant_id = 'b1020202-0202-4202-8202-b10202020202' AND key = 'tenant_owner';
    RAISE EXCEPTION 'FAIL (f1): tenant_owner key was renamed';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL (f1)%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS (f1): tenant_owner rename blocked: %', SQLERRM;
  END;

  -- (f2) renaming a template key TO a system key must raise.
  BEGIN
    UPDATE public.tenant_roles SET key = 'tenant_owner'
     WHERE tenant_id = 'b1020202-0202-4202-8202-b10202020202' AND key = 'librarian';
    RAISE EXCEPTION 'FAIL (f2): template key was renamed to tenant_owner';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL (f2)%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS (f2): rename-to-system-key blocked: %', SQLERRM;
  END;

  -- (f3) deactivating the owner key must raise.
  BEGIN
    UPDATE public.tenant_roles SET is_active = false
     WHERE tenant_id = 'b1020202-0202-4202-8202-b10202020202' AND key = 'tenant_owner';
    RAISE EXCEPTION 'FAIL (f3): tenant_owner key was deactivated';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL (f3)%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS (f3): tenant_owner deactivation blocked: %', SQLERRM;
  END;

  -- (f4) deleting the owner key row must raise.
  BEGIN
    DELETE FROM public.tenant_roles
     WHERE tenant_id = 'b1020202-0202-4202-8202-b10202020202' AND key = 'tenant_owner';
    RAISE EXCEPTION 'FAIL (f4): tenant_owner key row was deleted';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL (f4)%' THEN RAISE; END IF;
    RAISE NOTICE 'PASS (f4): tenant_owner delete blocked: %', SQLERRM;
  END;

  -- (f5) positive controls: display edit on a system row stays allowed,
  -- and renaming a template key stays allowed.
  UPDATE public.tenant_roles SET display_urdu = 'مالک (test)'
   WHERE tenant_id = 'b1020202-0202-4202-8202-b10202020202' AND key = 'tenant_owner';
  RAISE NOTICE 'PASS (f5a): display edit on tenant_owner row allowed';
  UPDATE public.tenant_roles SET key = 'librarian_renamed'
   WHERE tenant_id = 'b1020202-0202-4202-8202-b10202020202' AND key = 'librarian';
  RAISE NOTICE 'PASS (f5b): template key rename allowed';
END $$;

ROLLBACK;
