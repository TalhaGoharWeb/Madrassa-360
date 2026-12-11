-- ═══════════════════════════════════════════════════════════════════
-- 054_sync_fee_hardening_followup.sql — Wave 0 (W0A, database)
-- Audit remediation, 2026-12-10. Apply AFTER 048/049/050/052/053, in
-- numeric order; this file assumes 050 (sync_applied_ops +
-- sync_apply_idempotent), 052 (students.status + ux_students_identity)
-- and 053 (fee_apply_payment draft-then-post) are already applied.
-- Do NOT edit 048/049/050/052/053 — every fix below ships here.
--
-- Fixes (REG IDs from MASTER_ISSUE_REGISTRY.md):
--
--   REG-P2-012 — sync_apply_idempotent dedupe read unscoped + INSERT
--     policy attack surface (050:36-44, 84-110). Two changes:
--     (a) The dedupe read is now scoped to the caller's tenant: the
--         tenant is taken from p_payload->>'tenant_id' (the same value
--         sync_apply enforces) and the SELECT matches
--         (operation_id, tenant_id). A payload with no usable tenant_id
--         skips dedupe entirely and falls through to sync_apply, which
--         does its own auth — never a cross-tenant hit.
--     (b) The stored result is returned ONLY after an auth check:
--         the caller must be an active member of the tenant that owns
--         the stored row (is_tenant_member). In 050 the wrapper
--         returned the stored result before any auth check, so any
--         member who guessed an operation_id could read another
--         tenant's sync result.
--     (c) The INSERT policy is DROPPED and INSERT revoked: the wrapper
--         is SECURITY DEFINER (050), so its own bookkeeping INSERT
--         bypasses RLS and is unaffected; the policy only ever served
--         direct client INSERTs — i.e. the fabrication surface (any
--         member could INSERT a fake (operation_id, result) row and
--         poison later dedupe reads). SELECT stays: members may read
--         their own tenant's applied-ops rows.
--     Scope decision: the read is scoped to the caller's TENANT, not
--     to the individual operation owner. sync_applied_ops stores no
--     owner column, and a same-tenant retry by a different member
--     (e.g. a second cashier re-syncing) is a legitimate path.
--
--   REG-P2-013 — 050 shipped with no schema_migrations ledger stamp
--     (048/049/052 stamp it). Stamped below, plus the 054 stamp.
--
--   REG-P2-014 — 052 backfilled is_active = (status='active') once
--     but installed no mechanism keeping it true, and the identity
--     index misses NULL father_name duplicates:
--     (a) BEFORE INSERT OR UPDATE trigger trg_students_sync_is_active
--         re-derives NEW.is_active from NEW.status on every write, so
--         the invariant holds for client writes, sync_apply writes and
--         future backfills alike. The 052 backfill UPDATE is re-run
--         (idempotent) for rows written before this trigger exists.
--     (b) ux_students_identity is rebuilt NULL-safe: Postgres treats
--         NULL as distinct in a UNIQUE index, so lower(btrim(NULL))
--         never collided — two live students with the same name, NULL
--         father_name and the same class passed the 052 guard.
--         COALESCE maps NULL name/father_name to '' so the guard
--         fires. NOTE: father_name nullability could NOT be verified
--         from the repo — no CREATE TABLE students exists in any
--         migration (legacy table, def not in repo); the COALESCE fix
--         is correct whether the column is nullable or not.
--         The rebuild is guarded: if live duplicate groups exist under
--         the new key, the migration logs a WARNING and keeps the 052
--         index instead of failing the whole file; resolve the
--         duplicates and re-run to install the NULL-safe guard.
--         Pre-check query for the applier:
--           SELECT tenant_id, lower(btrim(COALESCE(name,''))),
--                  lower(btrim(COALESCE(father_name,''))), class_id,
--                  COUNT(*) FROM public.students
--            WHERE deleted_at IS NULL
--            GROUP BY 1,2,3,4 HAVING COUNT(*) > 1;
--         Residual (out of scope): class_id NULL also never collides
--         in a UNIQUE index; students are expected to always carry a
--         class_id, so this is not coalesced here.
--
--   REG-P2-015 — 'fees.delete' was never seeded, so the 027
--     fees_delete_tenant policy (which gates on it) could never pass
--     for any tenant user. Seeded + granted following the EXISTING
--     005/019 pattern:
--     * Seed row (005 pattern): ('fees.delete', 'Delete Fees',
--       'fees', 'Remove fee records'), ON CONFLICT (code) DO NOTHING,
--       plus the 019 label backfill (label_urdu 'فیس کا ریکارڈ ختم
--       کرنا', category_urdu 'فیس', sort_order 5 — the next slot after
--       fees.refund's 4).
--     * Global grant (005/019 "all tenant codes" pattern): the same
--       roles that hold every other .delete code — tenant_owner,
--       tenant_admin (005) and mohtamim, naib_mohtamim (019).
--       NOT granted to accountant or nazim_maliyat: 005's curated
--       accountant list deliberately omits fees.delete (it holds
--       finance.delete but only fees.view/create/collect/refund), and
--       fee-voucher deletion is a destructive money action reserved
--       to owner/admin. A tenant admin can grant it onward to any
--       role via the role editor (set_role_permissions).
--     * Per-tenant backfill: tenant_has_permission resolves through
--       tenant_roles/tenant_role_permissions (020), NOT the global
--       role_permissions — so the global grant alone would leave
--       every EXISTING tenant without the code (the 019/021 copy only
--       seeds roles that are new or hold zero permissions). The
--       backfill below inserts fees.delete into
--       tenant_role_permissions for every existing tenant role whose
--       template holds it. This does not violate 019's "never re-add
--       a deliberately removed permission" rule: the code never
--       existed, so no tenant could have removed it. New tenants get
--       it automatically via provision_role_templates (021), which
--       copies from the global catalog at provisioning time.
--
--   REG-P3-022 — fee_apply_payment dedupe ignored p_fee_id: the same
--     idempotency key on a different fee returned the ORIGINAL
--     payment (wrong receipt, wrong fee's balances). Dedupe scope is
--     now (tenant_id, idempotency_key, fee_id) — the SHARED CONTRACT
--     with the Dart side (W0B mints one key per collection attempt).
--     If the key exists for a DIFFERENT fee, the function now RAISES
--     a clear error instead of returning the wrong payment: the 042
--     partial unique index on payments (tenant_id, idempotency_key)
--     forbids a second row under the same key, so "process it as a
--     new payment" is not an option — fail-closed is the only honest
--     outcome, and a reused key across fees is a client bug, not a
--     retry. Signature UNCHANGED; the 053 draft-then-post flow,
--     auth checks, overpayment guard and atomic increment are copied
--     verbatim from 053.
--
--   REG-P3-026 — fee_apply_payment accepted an unvalidated
--     p_collected_by (any caller could attribute a collection to any
--     UUID). Rule: a non-null p_collected_by must be either
--     auth.uid() (the caller) or an ACTIVE member of the tenant.
--     is_tenant_member() takes only a tenant (004), so the named
--     collector's membership is checked against tenant_memberships
--     directly. The function is SECURITY DEFINER, so the check reads
--     the true membership rows (bypasses RLS). Anything else raises
--     before any money moves. NULL still defaults to the caller.
--
--   REG-P3-029 — sync_apply / sync_apply_idempotent had no explicit
--     REVOKE: fresh Postgres functions default to PUBLIC execute, so
--     anon could call them. Now: REVOKE ALL FROM PUBLIC + anon,
--     GRANT EXECUTE TO authenticated + service_role. Caller check
--     before locking this down: the Dart client calls
--     sync_apply_idempotent via the user's authenticated session
--     (lib/core/sync/sync_engine.dart:328); NO edge function calls
--     either RPC (grep over supabase/functions: zero hits); no anon
--     caller exists. service_role is granted (not just authenticated)
--     because REVOKE FROM PUBLIC would otherwise also strip it, and a
--     future service-role sync job must keep working — same pattern
--     as 021's provision_role_templates grant.
--
-- Idempotent: CREATE OR REPLACE / IF NOT EXISTS / ON CONFLICT DO
-- NOTHING throughout; the student-index rebuild warns-and-skips on
-- live duplicates instead of failing (see REG-P2-014 above).
-- ═══════════════════════════════════════════════════════════════════

-- ── REG-P2-013: ledger stamp for 050 ─────────────────────────────
INSERT INTO public.schema_migrations(version) VALUES ('050_sync_idempotency')
ON CONFLICT DO NOTHING;

-- ── REG-P2-012 (c): drop the fabricated-INSERT attack surface ────
-- The wrapper is SECURITY DEFINER (050), so its own bookkeeping
-- INSERT bypasses RLS: dropping this policy cannot break it.
DROP POLICY IF EXISTS sync_applied_ops_insert ON public.sync_applied_ops;
REVOKE INSERT ON public.sync_applied_ops FROM authenticated;
REVOKE ALL ON public.sync_applied_ops FROM anon;
REVOKE ALL ON public.sync_applied_ops FROM PUBLIC;
-- SELECT policy + SELECT grant from 050 stay: members may read their
-- own tenant's applied-ops rows; the wrapper does not need them
-- (SECURITY DEFINER), but direct reads are harmless and useful.

-- ── REG-P2-012 (a)+(b): tenant-scoped dedupe read + auth before ──
-- ── returning the stored result ──────────────────────────────────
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
  v_existing JSONB;
  v_result   JSONB;
  v_tenant   UUID;
BEGIN
  -- Fast path: no operation id → straight through (old clients).
  IF p_operation_id IS NULL OR p_operation_id = '' THEN
    RETURN public.sync_apply(
      p_entity, p_entity_id, p_base_revision, p_payload, p_op);
  END IF;

  -- 054 (REG-P2-012): scope the dedupe read to the caller's tenant.
  -- A payload with no usable tenant_id cannot be scoped: skip dedupe
  -- and let sync_apply enforce auth itself (never a cross-tenant hit).
  BEGIN
    v_tenant := NULLIF(p_payload->>'tenant_id', '')::UUID;
  EXCEPTION WHEN OTHERS THEN
    -- Malformed tenant_id: same behaviour as 050 — sync_apply decides.
    v_tenant := NULL;
  END;

  IF v_tenant IS NOT NULL THEN
    -- Dedupe check: was this exact op already applied FOR THIS TENANT?
    SELECT result INTO v_existing
      FROM public.sync_applied_ops
     WHERE operation_id = p_operation_id
       AND tenant_id = v_tenant;

    IF v_existing IS NOT NULL THEN
      -- Auth BEFORE returning the stored result: the caller must be an
      -- active member of the tenant that owns the stored row. Without
      -- this, any member who guesses an operation_id could read
      -- another tenant's sync result (the 050 hole).
      IF NOT public.is_tenant_member(v_tenant) THEN
        RAISE EXCEPTION 'sync_apply_idempotent: not an active member of tenant';
      END IF;
      -- Already applied: return the stored result, marked, WITHOUT
      -- re-applying. The client treats this as success.
      RETURN v_existing || jsonb_build_object('already_applied', true);
    END IF;
  END IF;

  -- Not seen before: apply for real.
  v_result := public.sync_apply(
    p_entity, p_entity_id, p_base_revision, p_payload, p_op);

  -- Record the application (only for definitive outcomes — transport
  -- failures never reach here; conflicts are recorded too so a retried
  -- conflicted op returns the same conflict instead of double-applying
  -- after the user resolves it elsewhere).
  BEGIN
    INSERT INTO public.sync_applied_ops
      (operation_id, tenant_id, entity, entity_id, result)
    VALUES
      (p_operation_id, v_tenant, p_entity, p_entity_id, v_result)
    ON CONFLICT (operation_id) DO NOTHING;
  EXCEPTION WHEN OTHERS THEN
    -- Dedupe bookkeeping must never fail the sync itself.
    NULL;
  END;

  RETURN v_result;
END;
$$;
COMMENT ON FUNCTION
  public.sync_apply_idempotent(TEXT, UUID, INT, JSONB, TEXT, TEXT) IS
  '054 (REG-P2-012): idempotent sync_apply wrapper. The dedupe read is '
  'scoped to (operation_id, tenant_id) and the stored result is returned '
  'only to an active member of that tenant; the sync_applied_ops INSERT '
  'policy was dropped (SECURITY DEFINER wrapper bypasses RLS, so its own '
  'bookkeeping INSERT is unaffected).';

-- ── REG-P2-014 (a): keep is_active = (status = 'active') ─────────
CREATE OR REPLACE FUNCTION public.trg_students_sync_is_active()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  -- is_active is derived, not independently settable: every write
  -- re-derives it from status (052's definition of the invariant).
  NEW.is_active := (NEW.status = 'active');
  RETURN NEW;
END;
$$;
COMMENT ON FUNCTION public.trg_students_sync_is_active() IS
  '054 (REG-P2-014): BEFORE trigger keeping students.is_active = '
  '(status = ''active'') on every write.';

DROP TRIGGER IF EXISTS trg_students_sync_is_active ON public.students;
CREATE TRIGGER trg_students_sync_is_active
  BEFORE INSERT OR UPDATE ON public.students
  FOR EACH ROW EXECUTE FUNCTION public.trg_students_sync_is_active();

-- Re-run the 052 backfill (idempotent) for rows written before this
-- trigger existed.
UPDATE public.students
   SET is_active = (status = 'active')
 WHERE is_active IS DISTINCT FROM (status = 'active');

-- ── REG-P2-014 (b): NULL-safe identity index ─────────────────────
-- Guarded rebuild: if live duplicate groups exist under the new
-- NULL-safe key, warn and keep the 052 index (the migration must not
-- fail the unrelated fixes above over dirty data). Resolve the
-- duplicates and re-run this migration to install the guard.
DO $$
DECLARE
  v_dupes INT;
BEGIN
  SELECT COUNT(*) INTO v_dupes FROM (
    SELECT 1
      FROM public.students
     WHERE deleted_at IS NULL
     GROUP BY tenant_id,
              lower(btrim(COALESCE(name, ''))),
              lower(btrim(COALESCE(father_name, ''))),
              class_id
    HAVING COUNT(*) > 1
  ) d;
  IF v_dupes > 0 THEN
    RAISE WARNING '054 REG-P2-014: % duplicate student identity group(s) under the NULL-safe key; ux_students_identity NOT replaced — resolve duplicates and re-run this migration to install the NULL-safe guard', v_dupes;
  ELSE
    DROP INDEX IF EXISTS public.ux_students_identity;
    CREATE UNIQUE INDEX ux_students_identity
      ON public.students (tenant_id, lower(btrim(COALESCE(name, ''))), lower(btrim(COALESCE(father_name, ''))), class_id)
      WHERE deleted_at IS NULL;
  END IF;
END $$;

-- ── REG-P2-015: seed 'fees.delete' + grant it ────────────────────
-- Seed row (005 pattern + 019 columns). label_urdu is NOT NULL since
-- 019, so it must be in the INSERT itself — a later UPDATE backfill
-- cannot save a row the INSERT never created (live failure 2026-12-11:
-- 23502 null value in column "label_urdu" on the first 054 run).
INSERT INTO public.permissions
  (code, name, module, description, label_urdu, category_urdu, sort_order)
VALUES
  ('fees.delete', 'Delete Fees', 'fees', 'Remove fee records',
   'فیس کا ریکارڈ ختم کرنا', 'فیس', 5)
ON CONFLICT (code) DO NOTHING;

-- 019 label backfill for the new code (sort_order 5: after fees.refund).
-- Kept as a no-op safety net for any row seeded without labels.
UPDATE public.permissions
   SET label_urdu    = 'فیس کا ریکارڈ ختم کرنا',
       category_urdu = 'فیس',
       sort_order    = 5
 WHERE code = 'fees.delete';

-- Global grant (005/019 "all tenant codes" pattern): the roles that
-- hold every other .delete code. Accountant / nazim_maliyat are
-- deliberately NOT included (see header).
INSERT INTO public.role_permissions (role_id, permission_id)
SELECT r.id, p.id
  FROM public.roles r
 CROSS JOIN public.permissions p
 WHERE r.name IN ('tenant_owner', 'tenant_admin', 'mohtamim', 'naib_mohtamim')
   AND p.code = 'fees.delete'
ON CONFLICT (role_id, permission_id) DO NOTHING;

-- Per-tenant backfill: tenant_has_permission resolves through
-- tenant_roles/tenant_role_permissions (020), so existing tenants need
-- the code copied into their editable catalogs. Safe w.r.t. 019's
-- "never re-add a deliberately removed permission" rule: the code
-- never existed, so no tenant could have removed it. New tenants get
-- it automatically via provision_role_templates (021).
INSERT INTO public.tenant_role_permissions (tenant_role_id, permission_id)
SELECT tr.id, p.id
  FROM public.tenant_roles tr
  JOIN public.roles r              ON r.name = tr.template_key
  JOIN public.role_permissions rp  ON rp.role_id = r.id
  JOIN public.permissions p        ON p.id = rp.permission_id
 WHERE p.code = 'fees.delete'
ON CONFLICT (tenant_role_id, permission_id) DO NOTHING;

-- ── REG-P3-022 + REG-P3-026: fee_apply_payment (053 base + fixes) ─
-- Copied verbatim from 053 except: (022) the dedupe read is scoped to
-- (tenant_id, idempotency_key, fee_id) and raises on key reuse across
-- fees; (026) p_collected_by is validated. Signature unchanged.
CREATE OR REPLACE FUNCTION public.fee_apply_payment(
  p_tenant_id        UUID,
  p_fee_id           UUID,
  p_amount_paisa     BIGINT,
  p_idempotency_key  TEXT,
  p_collected_by     UUID DEFAULT NULL,
  p_allow_overpayment BOOLEAN DEFAULT FALSE
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_fee        RECORD;
  v_amount     NUMERIC(14,2);
  v_existing   RECORD;
  v_receipt    TEXT;
  v_payment_id UUID;
  v_new_paid   NUMERIC(14,2);
  v_key        TEXT;
BEGIN
  -- ── auth: authenticated + active member (038 suspension-aware) +
  --    fees.collect (007/014: the fee-domain mutation code) ──
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'fee_apply_payment: not authenticated';
  END IF;
  IF NOT public.is_tenant_member(p_tenant_id) THEN
    RAISE EXCEPTION 'fee_apply_payment: not an active member of tenant';
  END IF;
  IF NOT public.tenant_has_permission(p_tenant_id, 'fees.collect') THEN
    RAISE EXCEPTION 'fee_apply_payment: missing fees.collect permission';
  END IF;

  -- ── 054 (REG-P3-026): p_collected_by is attribution, not a free
  --    choice. Accept NULL (defaults to the caller) or the caller
  --    themselves, or an ACTIVE member of this tenant. Anything else
  --    raises before any money moves: without this, any caller could
  --    attribute a collection to any UUID. is_tenant_member() takes
  --    only a tenant (004), so the named collector's membership is
  --    checked against tenant_memberships directly (SECURITY DEFINER
  --    bypasses RLS here, so the check reads the true rows).
  IF p_collected_by IS NOT NULL
     AND p_collected_by IS DISTINCT FROM auth.uid()
     AND NOT EXISTS (
           SELECT 1 FROM public.tenant_memberships tm
            WHERE tm.tenant_id = p_tenant_id
              AND tm.user_id   = p_collected_by
              AND tm.is_active
         ) THEN
    RAISE EXCEPTION 'fee_apply_payment: p_collected_by is not the caller or an active member of tenant';
  END IF;

  IF p_amount_paisa IS NULL OR p_amount_paisa <= 0 THEN
    RAISE EXCEPTION 'fee_apply_payment: amount must be positive';
  END IF;
  -- Integer paisa in, NUMERIC(14,2) rupees in the ledger — no double math.
  v_amount := p_amount_paisa::NUMERIC / 100;
  v_key := NULLIF(btrim(p_idempotency_key), '');

  -- ── idempotency: a retried attempt returns the original payment ──
  -- 054 (REG-P3-022): dedupe scope is (tenant_id, idempotency_key,
  -- fee_id) — the shared contract with the Dart side. A key already
  -- used for a DIFFERENT fee raises instead of returning the wrong
  -- payment: the 042 partial unique index on payments
  -- (tenant_id, idempotency_key) forbids a second row under the same
  -- key, so fail-closed is the only honest outcome.
  IF v_key IS NOT NULL THEN
    SELECT p.id, p.receipt_number, p.fee_id INTO v_existing
      FROM public.payments p
     WHERE p.tenant_id = p_tenant_id
       AND p.idempotency_key = v_key
     LIMIT 1;
    IF FOUND THEN
      IF v_existing.fee_id IS DISTINCT FROM p_fee_id THEN
        RAISE EXCEPTION 'fee_apply_payment: idempotency_key % already used for a different fee', v_key;
      END IF;
      SELECT f.amount_paid, f.amount_due INTO v_fee
        FROM public.fees f
       WHERE f.id = p_fee_id AND f.tenant_id = p_tenant_id;
      RETURN jsonb_build_object(
        'payment_id',     v_existing.id,
        'receipt_number', v_existing.receipt_number,
        'new_amount_paid', COALESCE(v_fee.amount_paid, 0),
        'new_balance',    COALESCE(v_fee.amount_due, 0) - COALESCE(v_fee.amount_paid, 0),
        'duplicate',      true
      );
    END IF;
  END IF;

  -- ── lock the voucher before reading its balance (no TOCTOU) ──
  SELECT * INTO v_fee
    FROM public.fees
   WHERE id = p_fee_id AND tenant_id = p_tenant_id
   FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'fee_apply_payment: fee not found';
  END IF;
  IF v_fee.deleted_at IS NOT NULL THEN
    RAISE EXCEPTION 'fee_apply_payment: fee is deleted';
  END IF;

  -- ── server-side overpayment guard ──
  IF NOT p_allow_overpayment
     AND v_fee.amount_paid + v_amount > v_fee.amount_due THEN
    RAISE EXCEPTION 'fee_apply_payment: overpayment rejected (balance %)',
      (v_fee.amount_due - v_fee.amount_paid);
  END IF;

  -- ── atomic increment: concurrent collectors converge ──
  UPDATE public.fees
     SET amount_paid = amount_paid + v_amount,
         paid_date   = CURRENT_DATE,
         updated_at  = now()
   WHERE id = p_fee_id
  RETURNING amount_paid INTO v_new_paid;

  -- ── server-minted receipt (tenant-scoped sequence) ──
  v_receipt := public.mint_fee_receipt(p_tenant_id);

  -- ── payment row; skip the trigger's increment (already applied) ──
  -- 053 (REG-P0-001): insert as 'draft', NOT 'posted'. 034's
  -- trg_payments_force_draft raises on any non-draft INSERT, and the
  -- app.finance_posting bypass is only ever set by the UPDATE posting
  -- triggers. posted_at is left NULL here; the posting trigger stamps
  -- it on the UPDATE below (COALESCE keeps a preset value, so passing
  -- one would also work — NULL is the cleaner draft state).
  PERFORM set_config('fee_apply.skip_trigger', 'true', true);
  v_payment_id := gen_random_uuid();
  INSERT INTO public.payments
    (id, tenant_id, student_id, fee_id, amount, payment_date, method,
     receipt_number, status, notes, created_by, idempotency_key)
  VALUES
    (v_payment_id, p_tenant_id, v_fee.student_id, p_fee_id, v_amount,
     CURRENT_DATE, 'cash', v_receipt, 'draft',
     'Fee collection ' || v_fee.month,
     COALESCE(p_collected_by, auth.uid()), v_key);

  -- ── post through the designed flow: draft → posted ──
  -- Allowed by finance_transition_guard (payments: draft → posted) and
  -- fires trg_payments_post → finance_post_payment(), which writes the
  -- canonical ledger transaction row. Without this step the payment
  -- would exist but the ledger would have no entry for it.
  UPDATE public.payments SET status = 'posted' WHERE id = v_payment_id;

  RETURN jsonb_build_object(
    'payment_id',     v_payment_id,
    'receipt_number', v_receipt,
    'new_amount_paid', v_new_paid,
    'new_balance',    v_fee.amount_due - v_new_paid,
    'duplicate',      false
  );
END;
$$;
COMMENT ON FUNCTION
  public.fee_apply_payment(UUID, UUID, BIGINT, TEXT, UUID, BOOLEAN) IS
  '054 (REG-P3-022/026, base 053 REG-P0-001): idempotent atomic fee '
  'collection. Integer paisa in; the increment, overpayment guard and '
  'receipt minting all happen server-side in one transaction. Retries '
  'with the same (idempotency_key, fee_id) return the original payment '
  '(duplicate=true) — never a second charge; the same key on a different '
  'fee raises. p_collected_by must be NULL, the caller, or an active '
  'member of the tenant. Posts via draft → posted so the 034 force-draft '
  'trigger passes and the 014 posting trigger writes the canonical '
  'ledger row.';

REVOKE ALL ON FUNCTION
  public.fee_apply_payment(UUID, UUID, BIGINT, TEXT, UUID, BOOLEAN) FROM PUBLIC;
REVOKE ALL ON FUNCTION
  public.fee_apply_payment(UUID, UUID, BIGINT, TEXT, UUID, BOOLEAN) FROM anon;
GRANT EXECUTE ON FUNCTION
  public.fee_apply_payment(UUID, UUID, BIGINT, TEXT, UUID, BOOLEAN) TO authenticated;

-- ── REG-P3-029: lock down sync RPC execute ───────────────────────
-- Caller check (see header): Dart uses an authenticated session; no
-- edge function or anon caller exists. service_role is granted so the
-- PUBLIC revoke does not strip a future service-role sync job.
REVOKE ALL ON FUNCTION
  public.sync_apply(TEXT, UUID, INT, JSONB, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION
  public.sync_apply(TEXT, UUID, INT, JSONB, TEXT) FROM anon;
GRANT EXECUTE ON FUNCTION
  public.sync_apply(TEXT, UUID, INT, JSONB, TEXT) TO authenticated, service_role;

REVOKE ALL ON FUNCTION
  public.sync_apply_idempotent(TEXT, UUID, INT, JSONB, TEXT, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION
  public.sync_apply_idempotent(TEXT, UUID, INT, JSONB, TEXT, TEXT) FROM anon;
GRANT EXECUTE ON FUNCTION
  public.sync_apply_idempotent(TEXT, UUID, INT, JSONB, TEXT, TEXT) TO authenticated, service_role;

-- ── ledger ───────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version) VALUES ('054_sync_fee_hardening_followup')
ON CONFLICT DO NOTHING;
