-- ═══════════════════════════════════════════════════════════════
-- Madrasa-360 SaaS — Migration 080: Wave A server-side security
-- (deep audit 2026-12-13, Area 1: SEC-H1, SEC-M5, SEC-M6, SEC-M12)
--
-- SEC-H1 — tenants_column_guard OR-logic (037:63-76): the old guard
-- RETURNed NEW as soon as ANY allow-listed column differed, so a
-- settings.update holder could bundle name='x' with
-- status/expires_at/slug/tenant_code changes in one PATCH and
-- extend their own licence / un-suspend their tenant. Redefined
-- below: RAISE if ANY column outside the allow-list differs
-- (to_jsonb OLD vs NEW, so future columns are platform-only by
-- default). Bypasses preserved exactly: no-JWT (seeds/service_role)
-- and platform admins unrestricted; tenant callers still need
-- settings.update; logo_url still restricted to the tenant's own
-- logo prefix. logo_url is now in the allow-list proper — under
-- 037 a logo-only UPDATE (the client's removeLogo NULLs logo_url
-- alone) matched no allow-listed column and raised; the prefix
-- check above remains its guard.
--
-- SEC-M5 — 078 RPCs transport_charge_monthly_fee /
-- canteen_record_sale were created with default PUBLIC EXECUTE
-- (anon-executable; internal auth checks mitigated). Revoked from
-- PUBLIC/anon, granted to authenticated (the Dart client calls
-- both with a user session).
--
-- SEC-M6 — sync_applied_ops_hygiene (050) was anon-executable:
-- anyone could delete dedupe rows older than 90 days and reopen
-- the sync replay window. No client/edge caller exists (grep
-- lib/ + supabase/functions/: none) — it is a maintenance/cron
-- function, so EXECUTE goes to service_role only.
-- finance_recalc_invoice / finance_trg_recalc_invoice: 034(i)
-- already revoked these from PUBLIC/anon/authenticated, but the
-- audit found them PUBLIC in the migration chain view / revoked
-- only live; re-revoking here makes a fresh deploy match live
-- regardless of apply order. No authenticated grant: callers are
-- triggers and SECURITY DEFINER functions (owner context).
--
-- SEC-M12 — fee writers did not stamp the sync counters on the
-- fees row. trg_sync_bump_revision (016) does bump fees.revision
-- on UPDATE, but nothing stamped server_version (the pull-sync
-- watermark, sync_engine: pull is `server_version > watermark`),
-- so a payment collected online never reached other devices'
-- local copies: their amount_paid stayed stale indefinitely and
-- a later offline edit of that fee row was based on pre-payment
-- state. fee_apply_payment (054 body verbatim + stamp),
-- trg_payments_fee_apply (048 body verbatim + stamp; the offline
-- queue path, same fees UPDATE) and transport_charge_monthly_fee
-- (078 body verbatim + stamp; amount_due sibling) now set
-- revision = revision + 1 AND
-- server_version = nextval('public.sync_server_version_seq')
-- on the fees UPDATE. The explicit revision bump is belt-and-
-- braces: if trg_sync_bump_revision is present it rewrites
-- NEW.revision := OLD.revision + 1 (same net +1); if a deploy
-- ever lacks the trigger, the explicit bump still holds.
--
-- 065/066 posture preserved: this migration does not touch
-- user_effective_permission / user_code_denied /
-- user_is_tenant_admin (stay revoked) nor tenant_has_permission /
-- scope_allows / result_class_id / is_guardian_of (keep EXECUTE).
--
-- Idempotent: CREATE OR REPLACE, DROP TRIGGER IF EXISTS +
-- CREATE TRIGGER, REVOKE/GRANT are safe no-ops on re-run.
-- ═══════════════════════════════════════════════════════════════


-- ── SEC-H1: tenants_column_guard, strict allow-list ────────────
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

  -- logo_url: only the tenant's own storage logo prefix.
  IF NEW.logo_url IS DISTINCT FROM OLD.logo_url THEN
    IF NEW.logo_url IS NOT NULL AND btrim(NEW.logo_url) <> ''
       AND NEW.logo_url NOT LIKE '%tenant-logos/' || OLD.id::text || '/%' THEN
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
$$;

DROP TRIGGER IF EXISTS tenants_column_guard ON public.tenants;
CREATE TRIGGER tenants_column_guard
  BEFORE UPDATE ON public.tenants
  FOR EACH ROW EXECUTE FUNCTION public.tenants_column_guard();

-- Trigger function: no direct caller needs EXECUTE.
REVOKE ALL ON FUNCTION public.tenants_column_guard()
  FROM PUBLIC, anon, authenticated;


-- ── SEC-M12: fee_apply_payment (054 verbatim + sync stamp) ──────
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
         updated_at  = now(),
         -- 080 (SEC-M12): stamp the sync counters so offline
         -- clients see this write (revision bump + pull watermark).
         revision    = revision + 1,
         server_version = nextval('public.sync_server_version_seq')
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
  '080 (SEC-M12, base 054 REG-P3-022/026): idempotent atomic fee '
  'collection; the fees UPDATE now stamps revision + server_version '
  'so offline clients pull the new amount_paid. Integer paisa in; '
  'increment, overpayment guard and receipt minting server-side in '
  'one transaction; same (idempotency_key, fee_id) retry returns the '
  'original payment (duplicate=true), key reuse on a different fee '
  'raises; p_collected_by must be NULL, the caller, or an active '
  'member; posts via draft -> posted so the ledger row is written.';

REVOKE ALL ON FUNCTION
  public.fee_apply_payment(UUID, UUID, BIGINT, TEXT, UUID, BOOLEAN)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  public.fee_apply_payment(UUID, UUID, BIGINT, TEXT, UUID, BOOLEAN)
  TO authenticated;


-- ── SEC-M12 sibling: trg_payments_fee_apply (048 verbatim + stamp) ──
CREATE OR REPLACE FUNCTION public.trg_payments_fee_apply()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_fee    RECORD;
  v_amount NUMERIC(14,2);
BEGIN
  IF current_setting('fee_apply.skip_trigger', true) = 'true' THEN
    RETURN NEW;
  END IF;

  IF NEW.fee_id IS NULL THEN
    RETURN NEW; -- finance flow (invoice_id) — untouched
  END IF;

  -- Mint the tenant-scoped receipt BEFORE the finance RCP trigger runs
  -- (this trigger's name sorts before trg_payments_fill_doc_numbers, and
  -- the finance trigger only fills when receipt_number IS NULL anyway).
  IF NEW.receipt_number IS NULL OR btrim(NEW.receipt_number) = '' THEN
    NEW.receipt_number := public.mint_fee_receipt(NEW.tenant_id);
  END IF;

  SELECT * INTO v_fee FROM public.fees WHERE id = NEW.fee_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'fee_apply: fee % not found', NEW.fee_id;
  END IF;
  IF v_fee.tenant_id IS DISTINCT FROM NEW.tenant_id THEN
    RAISE EXCEPTION 'fee_apply: tenant mismatch on fee %', NEW.fee_id;
  END IF;

  v_amount := NEW.amount;
  IF v_amount IS NULL OR v_amount <= 0 THEN
    RAISE EXCEPTION 'fee_apply: amount must be positive';
  END IF;
  -- Server-side overpayment guard (queue path always rejects; the RPC
  -- exposes p_allow_overpayment for its own pre-check).
  IF v_fee.amount_paid + v_amount > v_fee.amount_due THEN
    RAISE EXCEPTION 'fee_apply: overpayment rejected (paid % + % > due %)',
      v_fee.amount_paid, v_amount, v_fee.amount_due;
  END IF;

  -- Atomic increment — concurrent collectors converge, none is lost.
  UPDATE public.fees
     SET amount_paid = amount_paid + v_amount,
         paid_date   = CURRENT_DATE,
         updated_at  = now(),
         -- 080 (SEC-M12): stamp the sync counters so offline
         -- clients see this write (revision bump + pull watermark).
         revision    = revision + 1,
         server_version = nextval('public.sync_server_version_seq')
   WHERE id = NEW.fee_id;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_payments_fee_apply ON public.payments;
CREATE TRIGGER trg_payments_fee_apply
  BEFORE INSERT ON public.payments
  FOR EACH ROW EXECUTE FUNCTION public.trg_payments_fee_apply();

REVOKE ALL ON FUNCTION public.trg_payments_fee_apply()
  FROM PUBLIC, anon, authenticated;


-- ── SEC-M5 + SEC-M12 sibling: transport_charge_monthly_fee ─────
-- (078 verbatim + sync stamp on the fees UPDATE; grants below.)
CREATE OR REPLACE FUNCTION public.transport_charge_monthly_fee(
  p_tenant_id UUID,
  p_month     TEXT
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_rider   RECORD;
  v_charged INT := 0;
  v_skipped INT := 0;
  v_total   NUMERIC(12,2) := 0;
  v_due     DATE;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'transport_charge: not authenticated';
  END IF;
  IF NOT public.is_tenant_member(p_tenant_id) THEN
    RAISE EXCEPTION 'transport_charge: not an active member of tenant';
  END IF;
  IF NOT public.tenant_has_permission(p_tenant_id, 'transport.manage') THEN
    RAISE EXCEPTION 'transport_charge: missing transport.manage permission';
  END IF;
  IF NOT public.tenant_has_permission(p_tenant_id, 'fees.create') THEN
    RAISE EXCEPTION 'transport_charge: missing fees.create permission';
  END IF;
  IF p_month IS NULL OR p_month !~ '^[0-9]{4}-[0-9]{2}$' THEN
    RAISE EXCEPTION 'transport_charge: month must be YYYY-MM';
  END IF;
  v_due := (p_month || '-10')::date;

  FOR v_rider IN
    SELECT ts.student_id, ts.route_id, r.monthly_fee
      FROM public.transport_students ts
      JOIN public.transport_routes r
        ON r.id = ts.route_id AND r.tenant_id = ts.tenant_id
     WHERE ts.tenant_id = p_tenant_id
       AND ts.is_active
       AND r.monthly_fee > 0
  LOOP
    INSERT INTO public.transport_fee_charges
      (tenant_id, student_id, route_id, month, amount, created_by)
    VALUES (p_tenant_id, v_rider.student_id, v_rider.route_id,
            p_month, v_rider.monthly_fee, auth.uid())
    ON CONFLICT (tenant_id, student_id, month) DO NOTHING;
    IF NOT FOUND THEN
      v_skipped := v_skipped + 1;
      CONTINUE;
    END IF;

    UPDATE public.fees
       SET amount_due = amount_due + v_rider.monthly_fee,
           updated_at = now(),
           -- 080 (SEC-M12 sibling): stamp the sync counters so
           -- offline clients see this write.
           revision = revision + 1,
           server_version = nextval('public.sync_server_version_seq')
     WHERE tenant_id = p_tenant_id
       AND student_id = v_rider.student_id
       AND month = p_month
       AND deleted_at IS NULL;
    IF NOT FOUND THEN
      INSERT INTO public.fees
        (id, tenant_id, student_id, month, amount_due, amount_paid,
         due_date)
      VALUES (gen_random_uuid(), p_tenant_id, v_rider.student_id,
              p_month, v_rider.monthly_fee, 0, v_due);
    END IF;
    v_charged := v_charged + 1;
    v_total := v_total + v_rider.monthly_fee;
  END LOOP;

  RETURN jsonb_build_object(
    'charged', v_charged, 'skipped', v_skipped, 'total', v_total);
END;
$$;

-- SEC-M5: 078 RPCs — authenticated only (internal auth + membership
-- + permission checks remain the real gate).
REVOKE ALL ON FUNCTION
  public.transport_charge_monthly_fee(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  public.transport_charge_monthly_fee(UUID, TEXT) TO authenticated;

REVOKE ALL ON FUNCTION
  public.canteen_record_sale(UUID, UUID, INT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  public.canteen_record_sale(UUID, UUID, INT, UUID) TO authenticated;


-- ── SEC-M6: hygiene + finance recalc internals ──────────────────
-- sync_applied_ops_hygiene: maintenance/cron only, no client
-- caller — service_role only, no authenticated grant.
REVOKE ALL ON FUNCTION public.sync_applied_ops_hygiene()
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.sync_applied_ops_hygiene()
  TO service_role;

-- finance_recalc_*: trigger / SECURITY DEFINER internal callers
-- only (034(i) posture re-asserted for fresh deploys).
REVOKE ALL ON FUNCTION public.finance_recalc_invoice(UUID)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.finance_trg_recalc_invoice()
  FROM PUBLIC, anon, authenticated;


-- ── ledger ───────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version)
VALUES ('080_wave_a_security')
ON CONFLICT DO NOTHING;
