-- ═══════════════════════════════════════════════════════════════════
-- 048_fee_payment_hardening.sql — harden the legacy fee-collection money path
--
-- Problem (verified in code review):
--   * collect_fee_screen.dart did read-modify-write:
--       widget.fee.copyWith(amountPaid: widget.fee.amountPaid + amount)
--     then upserted the ABSOLUTE total. Two offline cashiers → sync →
--     last-write-wins erases one cashier's payment. Cash taken, record gone.
--   * No idempotency: a retry after a timeout mints a second payment row
--     (double-charge). 042 added idempotency_key to payments/expenses/
--     income but the fee flow never used it.
--   * Receipt numbers were client-side `#FEE-<month>-<id6>` derived from
--     the VOUCHER id — two partial payments on one voucher share one
--     receipt number a parent can dispute.
--
-- Fix (mirrors the finance stack's proven pattern: 014/028 server-minted
-- RCP- receipts, 034 atomic `amount_paid = amount_paid + v_alloc`):
--   (a) idempotency_key on public.fees (payments got it in 042) with the
--       same partial-unique convention: UNIQUE (tenant_id, idempotency_key)
--       WHERE idempotency_key IS NOT NULL.
--   (b) payments.fee_id — links a payment row to the legacy fee voucher it
--       settles (finance flow uses invoice_id; the fee flow had no link).
--   (c) receipt_sequences — tenant-scoped monotonic counter; the fee flow
--       mints `FEE-YYYY-NNNNNN` per tenant (finance keeps its global
--       RCP- sequence from 028 — untouched).
--   (d) fee_apply_payment RPC — the ONLY online writer for fee collection:
--       auth (member + fees.collect) → idempotency check → row lock →
--       overpayment guard → atomic increment → server-minted receipt →
--       payment row. Returns (payment_id, receipt_number, new_amount_paid,
--       new_balance, duplicate).
--   (e) trg_payments_fee_apply — BEFORE INSERT trigger on payments for the
--       OFFLINE path: when sync_apply inserts a queued payment carrying
--       fee_id, the trigger mints the receipt (if absent) and applies the
--       atomic increment. The RPC sets a transaction-local flag so the
--       trigger skips rows the RPC already handled (no double-apply).
--
-- Idempotent: IF NOT EXISTS / CREATE OR REPLACE throughout.
-- ═══════════════════════════════════════════════════════════════════

-- ── (a) fees.idempotency_key ─────────────────────────────────────
ALTER TABLE public.fees ADD COLUMN IF NOT EXISTS idempotency_key TEXT;

-- Find live duplicates BEFORE applying (same comment convention as 042):
--   SELECT tenant_id, idempotency_key, COUNT(*) FROM public.fees
--    WHERE idempotency_key IS NOT NULL GROUP BY 1,2 HAVING COUNT(*) > 1;
CREATE UNIQUE INDEX IF NOT EXISTS ux_fees_idem
  ON public.fees (tenant_id, idempotency_key)
  WHERE idempotency_key IS NOT NULL;

-- ── (b) payments.fee_id ──────────────────────────────────────────
ALTER TABLE public.payments
  ADD COLUMN IF NOT EXISTS fee_id UUID REFERENCES public.fees(id) ON DELETE SET NULL;

CREATE INDEX IF NOT EXISTS ix_payments_fee_id
  ON public.payments (fee_id) WHERE fee_id IS NOT NULL;

-- ── (c) receipt_sequences (tenant-scoped) ────────────────────────
CREATE TABLE IF NOT EXISTS public.receipt_sequences (
  tenant_id   UUID        PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  last_number BIGINT      NOT NULL DEFAULT 0 CHECK (last_number >= 0),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
COMMENT ON TABLE public.receipt_sequences IS
  '048: tenant-scoped receipt counter for the legacy fee flow. '
  'Bumped only inside mint_fee_receipt (row-locked).';

-- No direct access: only SECURITY DEFINER functions touch this table.
ALTER TABLE public.receipt_sequences ENABLE ROW LEVEL SECURITY;
-- (No policies: default-deny for anon/authenticated; definer bypasses RLS.)

CREATE OR REPLACE FUNCTION public.mint_fee_receipt(p_tenant_id UUID)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_n BIGINT;
BEGIN
  INSERT INTO public.receipt_sequences (tenant_id, last_number)
  VALUES (p_tenant_id, 1)
  ON CONFLICT (tenant_id) DO UPDATE
    SET last_number = receipt_sequences.last_number + 1,
        updated_at  = now()
  RETURNING last_number INTO v_n;

  RETURN 'FEE-' || to_char(now(), 'YYYY') || '-' || lpad(v_n::text, 6, '0');
END;
$$;
COMMENT ON FUNCTION public.mint_fee_receipt(UUID) IS
  '048: mints the next tenant-scoped fee receipt number (FEE-YYYY-NNNNNN). '
  'Atomic via the row-locked upsert.';

REVOKE ALL ON FUNCTION public.mint_fee_receipt(UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.mint_fee_receipt(UUID) FROM anon;
-- authenticated gets no direct grant either: only fee_apply_payment and the
-- trigger call it, both SECURITY DEFINER.

-- ── (e) trigger: offline/queue path ──────────────────────────────
-- Fires when sync_apply inserts a queued payment that carries fee_id
-- (the offline fee-collection op). Mints the receipt when absent and
-- applies the ATOMIC increment — the same guarantee the RPC gives.
-- The RPC sets fee_apply.skip_trigger (transaction-local) because it
-- already performed the increment itself.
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
         updated_at  = now()
   WHERE id = NEW.fee_id;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_payments_fee_apply ON public.payments;
CREATE TRIGGER trg_payments_fee_apply
  BEFORE INSERT ON public.payments
  FOR EACH ROW EXECUTE FUNCTION public.trg_payments_fee_apply();

-- ── (d) fee_apply_payment RPC (online path) ───────────────────────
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
  PERFORM set_config('fee_apply.skip_trigger', 'true', true);
  v_payment_id := gen_random_uuid();
  INSERT INTO public.payments
    (id, tenant_id, student_id, fee_id, amount, payment_date, method,
     receipt_number, status, posted_at, notes, created_by, idempotency_key)
  VALUES
    (v_payment_id, p_tenant_id, v_fee.student_id, p_fee_id, v_amount,
     CURRENT_DATE, 'cash', v_receipt, 'posted', now(),
     'Fee collection ' || v_fee.month,
     COALESCE(p_collected_by, auth.uid()), v_key);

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
  '048: idempotent atomic fee collection. Integer paisa in; the increment, '
  'overpayment guard and receipt minting all happen server-side in one '
  'transaction. Retries with the same idempotency_key return the original '
  'payment (duplicate=true) — never a second charge.';

REVOKE ALL ON FUNCTION
  public.fee_apply_payment(UUID, UUID, BIGINT, TEXT, UUID, BOOLEAN) FROM PUBLIC;
REVOKE ALL ON FUNCTION
  public.fee_apply_payment(UUID, UUID, BIGINT, TEXT, UUID, BOOLEAN) FROM anon;
GRANT EXECUTE ON FUNCTION
  public.fee_apply_payment(UUID, UUID, BIGINT, TEXT, UUID, BOOLEAN) TO authenticated;

-- ── ledger ───────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version) VALUES ('048_fee_payment_hardening')
ON CONFLICT DO NOTHING;
