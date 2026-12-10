-- ═══════════════════════════════════════════════════════════════════
-- 053_fee_apply_posting_fix.sql
-- REG-P0-001 fix (audit 2026-12-10, confirmed in code by Gohar)
--
-- Problem: 048's fee_apply_payment INSERTed the payment row with
-- status='posted'. The live 034 trigger trg_payments_force_draft
-- (BEFORE INSERT) raises on any non-draft INSERT unless the GUC
-- app.finance_posting is 'on' — and that GUC is only ever set inside
-- the BEFORE UPDATE posting triggers, which never fire on INSERT.
-- So the first fee collection after 048 raised:
--   finance: payments.<id> must be inserted with status 'draft'
--   (got posted)
--
-- Worse, merely setting the GUC before the INSERT would be the WRONG
-- fix: trg_payments_post (014) is a BEFORE UPDATE OF status trigger,
-- so a directly-inserted 'posted' row would never create the
-- canonical ledger transaction row — money collected, no ledger entry.
--
-- Fix: use the system's own designed posting flow — INSERT as 'draft'
-- (passes the force-draft trigger), then UPDATE status to 'posted'
-- in the same transaction. The UPDATE is allowed by
-- finance_transition_guard (payments: draft → posted) and fires
-- trg_payments_post → finance_post_payment(), which writes the
-- canonical transactions row (income/fee) and allocates against the
-- invoice when invoice_id is set. 048's function is replaced wholesale
-- (CREATE OR REPLACE); the signature, auth checks, idempotency,
-- overpayment guard and atomic increment are unchanged.
--
-- Idempotent: CREATE OR REPLACE + ON CONFLICT DO NOTHING on the
-- version row. Safe to re-run.
-- ═══════════════════════════════════════════════════════════════════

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

  IF p_amount_paisa IS NULL OR p_amount_paisa <= 0 THEN
    RAISE EXCEPTION 'fee_apply_payment: amount must be positive';
  END IF;
  -- Integer paisa in, NUMERIC(14,2) rupees in the ledger — no double math.
  v_amount := p_amount_paisa::NUMERIC / 100;
  v_key := NULLIF(btrim(p_idempotency_key), '');

  -- ── idempotency: a retried attempt returns the original payment ──
  IF v_key IS NOT NULL THEN
    SELECT p.id, p.receipt_number INTO v_existing
      FROM public.payments p
     WHERE p.tenant_id = p_tenant_id
       AND p.idempotency_key = v_key
     LIMIT 1;
    IF FOUND THEN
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
  '053 (REG-P0-001): idempotent atomic fee collection. Integer paisa in; '
  'the increment, overpayment guard and receipt minting all happen '
  'server-side in one transaction. Retries with the same idempotency_key '
  'return the original payment (duplicate=true) — never a second charge. '
  'Posts via draft → posted so the 034 force-draft trigger passes and the '
  '014 posting trigger writes the canonical ledger row.';

REVOKE ALL ON FUNCTION
  public.fee_apply_payment(UUID, UUID, BIGINT, TEXT, UUID, BOOLEAN) FROM PUBLIC;
REVOKE ALL ON FUNCTION
  public.fee_apply_payment(UUID, UUID, BIGINT, TEXT, UUID, BOOLEAN) FROM anon;
GRANT EXECUTE ON FUNCTION
  public.fee_apply_payment(UUID, UUID, BIGINT, TEXT, UUID, BOOLEAN) TO authenticated;

INSERT INTO public.schema_migrations(version) VALUES ('053_fee_apply_posting_fix')
ON CONFLICT DO NOTHING;
