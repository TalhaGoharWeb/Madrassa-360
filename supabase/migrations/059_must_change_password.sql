-- ═══════════════════════════════════════════════════════════════════
-- 059_must_change_password.sql — Wave 4 (W4C, navigation + invitations)
-- Audit remediation, 2026-12-10. Apply in numeric order after 058.
-- Do NOT edit earlier migrations — every fix below ships here.
-- FILE ONLY — never applied live by this worker. Parse-validated with
-- pglast; planner behaviour and the RLS interplay are unproven until
-- staging. DEPLOYMENT ORDER: apply 059 live BEFORE shipping the client
-- build that gates on the flag — against a pre-059 server the client
-- read fails (unknown column) and the gate treats it as "no flag"
-- (offline tolerance), so nothing breaks, but no user is forced.
-- Conversely, do NOT apply 059 live before ChangePasswordScreen calls
-- clear_must_change_password() after a successful password change
-- — that wiring has now LANDED (Wave 4 mop-up, W4M): the change screen
-- calls the RPC in forced mode and blocks exit until changed, and the
-- AuthGate + login single-tenant paths gate on the same flag. 059 may
-- be applied live once this client build ships.
--
-- Fixes (REG IDs from MASTER_ISSUE_REGISTRY.md):
--
--   REG-P3-056 — No first-login/forced-password-change step for any role.
--     (a) public.tenant_memberships.must_change_password BOOLEAN
--         NOT NULL DEFAULT true. Every membership created after this
--         migration lands is flagged by default — including users the
--         wizard creates through the manage-users edge function
--         (create_user + assign_membership INSERTs omit the column),
--         so no edge-function change is needed to set the flag.
--         Pre-existing rows are backfilled to false in the same file:
--         nobody who already uses the app is suddenly locked out.
--     (b) public.clear_must_change_password(p_tenant_id UUID) —
--         SECURITY DEFINER RPC. Clears the flag for the CALLER's own
--         membership row in that tenant only (auth.uid() must match
--         the row's user_id) and returns true when a row was cleared.
--         The client calls it once, immediately after a successful
--         password change. There is deliberately NO client-side UPDATE
--         path: "users read own memberships" (004, reaffirmed 041) is
--         SELECT-only, so a user cannot clear their own flag with a
--         direct PostgREST UPDATE — only this RPC (which the client
--         cannot call with another user's id) or a tenant/platform
--         admin (existing FOR ALL policies on tenant_memberships —
--         an admin action, not a user bypass) can clear it.
--     (c) Reads need no new policy: the flag is a column on
--         tenant_memberships, readable under the existing
--         "users read own memberships" policy (user_id = auth.uid()).
--         The tenant picker reads it with that policy; on read failure
--         (offline, or a pre-059 server where the column does not
--         exist yet) the client proceeds into the shell — offline
--         tolerance, matching selectTenant's existing posture.
--
--   REG-P2-034 — No invitation workflow; admin-chosen passwords handed
--     out-of-band. DECISION (Wave 4, W4C — smaller honest fix):
--     NO email-invite flow is built in this wave. A full flow
--     (edge-function invite token + email + set-your-own-password
--     screen) is a large build; the honest fix is (a) the wizard
--     documents the out-of-band handover in the UI (step-1 note +
--     summary line) and (b) this migration's forced-change flag makes
--     the handover safe: an admin-known password cannot persist past
--     the user's first login. ROADMAP ITEM (not built here):
--     Supabase auth.admin.inviteUserByEmail + a set-password screen,
--     replacing the admin-chosen password entirely.
--
-- Client wiring — LANDED (Wave 4 mop-up, W4M):
--   1. lib/presentation/screens/auth/change_password_screen.dart —
--      forced mode calls clear_must_change_password(current tenant id)
--      after updatePassword succeeds and blocks exit until changed.
--   2. lib/presentation/screens/auth/auth_gate.dart (via
--      auth_routing.dart postAuthDestination) + login_screen.dart —
--      the single-tenant direct-to-shell path applies the same flag
--      check as the tenant picker.
-- ═══════════════════════════════════════════════════════════════════

-- ── (a) flag column: default true for new memberships ──────────────
ALTER TABLE public.tenant_memberships
  ADD COLUMN IF NOT EXISTS must_change_password BOOLEAN NOT NULL DEFAULT true;

-- Backfill: every membership that predates this migration is NOT
-- flagged — existing users keep working with their current password.
-- Only memberships created after this file runs carry the flag.
UPDATE public.tenant_memberships
  SET must_change_password = false
  WHERE must_change_password IS TRUE;

COMMENT ON COLUMN public.tenant_memberships.must_change_password IS
  'REG-P3-056: true until the user changes their password after first login. '
  'Default true for new memberships (wizard-created users included); '
  'clear only via clear_must_change_password() after a successful change.';


-- ── (b) clear RPC: caller''s own row, own tenant only ──────────────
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
  -- The caller can only ever clear their OWN membership row: auth.uid()
  -- is matched against the row, never trusted from the argument. The
  -- tenant id comes from the caller, but the row must belong to them.
  UPDATE public.tenant_memberships
    SET must_change_password = false
    WHERE tenant_id = p_tenant_id
      AND user_id = auth.uid()
      AND must_change_password IS TRUE
    RETURNING true INTO v_cleared;

  RETURN COALESCE(v_cleared, false);
END;
$$;

COMMENT ON FUNCTION public.clear_must_change_password(UUID) IS
  'REG-P3-056: clears must_change_password for the caller''s own membership '
  'row in p_tenant_id. Called once by the client after a successful '
  'password change. Returns true when a flagged row was cleared.';

-- Authenticated users may execute it; the auth.uid() match inside the
-- function is the authorisation — the function never touches another
-- user's row.
REVOKE ALL ON FUNCTION public.clear_must_change_password(UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.clear_must_change_password(UUID)
  TO authenticated;


-- ── ledger ───────────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version)
VALUES ('059_must_change_password')
ON CONFLICT DO NOTHING;
