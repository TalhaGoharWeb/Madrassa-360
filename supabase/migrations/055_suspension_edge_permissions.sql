-- ═══════════════════════════════════════════════════════════════════
-- 055_suspension_edge_permissions.sql — REG-P1-008 + REG-P3-027
--
-- (A) REG-P1-008 — Suspension bypass via Edge Functions (P1).
--     user_effective_permission() (020) had no tenant-active check:
--     it returned TRUE for members of a suspended tenant. The RLS/RPC
--     path was already closed by 049 (tenant_has_permission() ANDs
--     tenant_is_active()), but the Edge Function path calls this RPC
--     directly as service_role (guard.ts hasEffectivePermission), so a
--     suspended tenant's admin kept working through manage-users /
--     send-notification / upload-image. Fix: AND tenant_is_active()
--     into BOTH grant branches (role grant AND explicit user grant) of
--     user_effective_permission(). This also closes the delegation
--     ceiling (019 delegation_ceiling_check calls it) and the 022 scope
--     provisioning for suspended tenants.
--
--     Platform-admin bypass PRESERVED — and it needs no special case
--     here: platform admins never rely on user_effective_permission().
--     tenant_has_permission() short-circuits on is_platform_admin()
--     BEFORE calling it (049), and the edge functions authorize
--     platform admins via their platform_admins row, not via this RPC.
--     manage-tenant's suspend/reactivate flow (tenant_set_status, 049)
--     is untouched. The edge layer adds its own explicit gate as well
--     (guard.ts requireTenantActive, used by the three functions) so a
--     suspended tenant's member gets a clean 403 tenant_suspended
--     instead of a misleading "missing permission" 403.
--
--     Grants unchanged: CREATE OR REPLACE keeps them, and the 031
--     revocation (authenticated/anon may NOT call this RPC directly —
--     service_role only) still stands.
--
-- (B) REG-P3-027 — Literal role keys in admin helpers; no
--     rename/delete protection (P3).
--     DECISION — literals ACCEPTED, protection FIXED (trigger below).
--     Why the literals stay: 'tenant_owner' / 'tenant_admin' are not
--     tenant-editable data. They are system-reserved rank constants
--     whose single source of truth is the CHECK constraint on
--     tenant_memberships.role (004_memberships.sql: the role column
--     admits exactly ten literal keys). Renaming one would require a
--     data migration altering that CHECK plus every membership row —
--     a lookup/constant table would not remove the literals, it would
--     only move them, while adding a join to every hot authz helper.
--     The REAL gap was different: tenant_roles rows (the per-tenant
--     catalog) are freely updatable/deletable by roles.assign holders,
--     so a tenant admin could rename, deactivate, or delete the
--     tenant_roles row for 'tenant_owner' and silently strip every
--     owner role-grant in the tenant (user_effective_permission joins
--     tenant_roles.key = tenant_memberships.role). protect_last_owner
--     (019) guards membership rows only, not catalog rows. Fix: the
--     trigger below blocks key renames (in either direction),
--     deactivation, and deletion of the two system keys. No live code
--     renames or deletes tenant_roles rows (verified: no DELETE/UPDATE
--     of key in migrations, edge functions, or lib/; 021 only updates
--     description/is_template_default), so this blocks no legitimate
--     operation. Template (non-system) keys stay fully editable.
--
-- Idempotent: CREATE OR REPLACE / DROP TRIGGER IF EXISTS.
-- ═══════════════════════════════════════════════════════════════════


-- ── (A) user_effective_permission: suspended tenants grant nothing ──
-- Same signature and deny-first structure as 020; the only change is
-- the tenant_is_active() conjunct in both grant branches.

CREATE OR REPLACE FUNCTION public.user_effective_permission(p_tenant_id UUID, p_user_id UUID, p_code TEXT)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT public.tenant_is_active(p_tenant_id)
     AND NOT public.user_code_denied(p_tenant_id, p_user_id, p_code)
     AND (
           EXISTS ( -- role grant via the tenant's editable role catalog
             SELECT 1
               FROM public.tenant_memberships tm
               JOIN public.tenant_roles tr
                 ON tr.tenant_id = tm.tenant_id
                AND tr.key       = tm.role
                AND tr.is_active
               JOIN public.tenant_role_permissions trp ON trp.tenant_role_id = tr.id
               JOIN public.permissions p             ON p.id = trp.permission_id
              WHERE tm.tenant_id = p_tenant_id
                AND tm.user_id   = p_user_id
                AND tm.is_active
                AND p.code       = p_code
           )
        OR EXISTS ( -- explicit per-user grant override
             SELECT 1
               FROM public.user_permissions up
               JOIN public.permissions p ON p.id = up.permission_id
              WHERE up.tenant_id = p_tenant_id
                AND up.user_id   = p_user_id
                AND p.code       = p_code
                AND up.effect     = 'grant'
           )
         );
$$;

COMMENT ON FUNCTION public.user_effective_permission(UUID, UUID, TEXT) IS
  '055 (REG-P1-008): returns FALSE for suspended/expired/cancelled tenants (tenant_is_active). Platform admins do not rely on this function — see tenant_has_permission short-circuit.';


-- ── (B) System role keys in tenant_roles are immutable ──────────────
-- Blocks: renaming a system key, renaming a template key TO a system
-- key, deactivating a system key, deleting a system-key row. INSERTs
-- are untouched (seeding/backfill must still be able to create them),
-- and reactivating a deactivated system key (is_active false -> true)
-- is allowed as a recovery path. Display-name/description edits stay
-- allowed: only key / is_active-off / DELETE are guarded.

CREATE OR REPLACE FUNCTION public.protect_system_role_keys()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    IF OLD.key IN ('tenant_owner', 'tenant_admin') THEN
      RAISE EXCEPTION 'tenant_roles: system role key "%" cannot be deleted', OLD.key;
    END IF;
    RETURN OLD;
  END IF;

  -- UPDATE
  IF OLD.key IN ('tenant_owner', 'tenant_admin')
     OR NEW.key IN ('tenant_owner', 'tenant_admin') THEN
    IF NEW.key IS DISTINCT FROM OLD.key THEN
      RAISE EXCEPTION 'tenant_roles: system role key "%" cannot be renamed', OLD.key;
    END IF;
    IF OLD.is_active AND NOT NEW.is_active THEN
      RAISE EXCEPTION 'tenant_roles: system role key "%" cannot be deactivated', OLD.key;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS tenant_roles_protect_system_keys ON public.tenant_roles;
CREATE TRIGGER tenant_roles_protect_system_keys
  BEFORE UPDATE OR DELETE ON public.tenant_roles
  FOR EACH ROW EXECUTE FUNCTION public.protect_system_role_keys();

COMMENT ON FUNCTION public.protect_system_role_keys() IS
  '055 (REG-P3-027): tenant_owner/tenant_admin catalog rows cannot be renamed, deactivated, or deleted. Template keys stay editable.';


-- ── ledger ───────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version) VALUES ('055_suspension_edge_permissions')
ON CONFLICT DO NOTHING;
