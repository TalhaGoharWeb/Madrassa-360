-- ═══════════════════════════════════════════════════════════════════
-- 056_finance_create_invoice_atomic.sql — REG-P2-043
--
-- `createInvoice` was not atomic: the client inserted the invoice
-- header, then looped over the line items as separate writes. A crash
-- (or a rejected item) mid-loop left an orphan DRAFT header with no
-- items — an invoice that could never be issued, only deleted by hand.
--
-- Fix: ONE server transaction. `finance_create_invoice` inserts the
-- header + every item inside a single function call, so any failure
-- rolls the whole invoice back — header included. It mirrors the
-- `fee_apply_payment` pattern (048):
--   * SECURITY DEFINER, auth.uid() + is_tenant_member() +
--     tenant_has_permission('finance.create') up front;
--   * integer paisa in (p_tax_total_paisa, per-item unit_amount_paisa),
--     NUMERIC(14,2) rupees in the tables — no double math anywhere;
--   * idempotent on the client-generated invoice id: a retried attempt
--     (e.g. after a client timeout) returns the already-created invoice
--     instead of minting a second header; item ids are likewise
--     upsert-safe (ON CONFLICT DO NOTHING);
--   * the invoice_number is filled by trg_invoices_fill_doc_numbers
--     (014) and totals by finance_recalc_invoice (014), exactly as the
--     old two-step flow produced them — the returned row is the final
--     draft.
--
-- Client wiring: LocalFinanceRepository.createInvoice calls this RPC
-- online and falls back to ONE local Drift transaction (header + items
-- + queue rows) when offline — the same all-or-nothing guarantee on
-- both paths. The old header-then-items loop is deleted.
--
-- Live-DB verification: test/db/11_finance_create_invoice_056.sql
-- (rolled back; run against staging after applying this migration).
-- pglast-validated only here — trigger ordering vs RLS and the
-- receipt/number sequences are unproven until staging, per DATABASE.md.
--
-- Idempotent: CREATE OR REPLACE / ON CONFLICT DO NOTHING.
-- ═══════════════════════════════════════════════════════════════════

CREATE OR REPLACE FUNCTION public.finance_create_invoice(
  p_tenant_id        UUID,
  p_invoice_id       UUID,
  p_student_id       UUID,
  p_fee_structure_id UUID DEFAULT NULL,
  p_billing_month    TEXT DEFAULT NULL,
  p_issue_date       DATE DEFAULT CURRENT_DATE,
  p_due_date         DATE DEFAULT NULL,
  p_tax_total_paisa  BIGINT DEFAULT 0,
  p_notes            TEXT DEFAULT NULL,
  p_created_by       UUID DEFAULT NULL,
  p_items            JSONB DEFAULT '[]'::jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_tenant  UUID;
  v_out     JSONB;
  v_item    JSONB;
  v_qty     NUMERIC(10,2);
  v_unit    NUMERIC(14,2);
BEGIN
  -- ── auth: authenticated + active member + finance.create (mirrors 048) ──
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'finance_create_invoice: not authenticated';
  END IF;
  IF NOT public.is_tenant_member(p_tenant_id) THEN
    RAISE EXCEPTION 'finance_create_invoice: not an active member of tenant';
  END IF;
  IF NOT public.tenant_has_permission(p_tenant_id, 'finance.create') THEN
    RAISE EXCEPTION 'finance_create_invoice: missing finance.create permission';
  END IF;

  -- ── argument validation (raises before any row is written) ──
  IF p_invoice_id IS NULL THEN
    RAISE EXCEPTION 'finance_create_invoice: invoice id is required';
  END IF;
  IF p_student_id IS NULL THEN
    RAISE EXCEPTION 'finance_create_invoice: student id is required';
  END IF;
  IF p_due_date IS NULL THEN
    RAISE EXCEPTION 'finance_create_invoice: due date is required';
  END IF;
  IF p_tax_total_paisa IS NULL OR p_tax_total_paisa < 0 THEN
    RAISE EXCEPTION 'finance_create_invoice: tax must be non-negative';
  END IF;
  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array'
     OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'finance_create_invoice: at least one item is required';
  END IF;

  -- ── idempotency: a retried attempt returns the original invoice ──
  SELECT tenant_id INTO v_tenant
    FROM public.invoices WHERE id = p_invoice_id;
  IF FOUND THEN
    IF v_tenant IS DISTINCT FROM p_tenant_id THEN
      RAISE EXCEPTION
        'finance_create_invoice: invoice id belongs to another tenant';
    END IF;
    SELECT to_jsonb(i) INTO v_out
      FROM public.invoices i WHERE i.id = p_invoice_id;
    RETURN v_out;
  END IF;

  -- ── references must belong to this tenant (FKs alone cannot check that) ──
  PERFORM 1 FROM public.students
   WHERE id = p_student_id AND tenant_id = p_tenant_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'finance_create_invoice: student not found in tenant';
  END IF;
  IF p_fee_structure_id IS NOT NULL THEN
    PERFORM 1 FROM public.fee_structures
     WHERE id = p_fee_structure_id AND tenant_id = p_tenant_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION
        'finance_create_invoice: fee structure not found in tenant';
    END IF;
  END IF;

  -- ── header (draft; number + totals filled by the 014 triggers) ──
  INSERT INTO public.invoices
    (id, tenant_id, student_id, fee_structure_id, billing_month,
     issue_date, due_date, tax_total, status, notes, created_by)
  VALUES
    (p_invoice_id, p_tenant_id, p_student_id, p_fee_structure_id,
     p_billing_month, p_issue_date, p_due_date,
     p_tax_total_paisa::NUMERIC / 100, 'draft', p_notes,
     COALESCE(p_created_by, auth.uid()));

  -- ── items: any invalid item raises and the WHOLE transaction rolls
  --    back — header included. That is the atomicity guarantee. ──
  FOR v_item IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    IF v_item ->> 'description' IS NULL
       OR btrim(v_item ->> 'description') = '' THEN
      RAISE EXCEPTION 'finance_create_invoice: item description is required';
    END IF;
    v_qty := COALESCE((v_item ->> 'quantity')::NUMERIC, 1);
    IF v_qty <= 0 THEN
      RAISE EXCEPTION
        'finance_create_invoice: item quantity must be positive';
    END IF;
    IF (v_item ->> 'unit_amount_paisa') IS NULL
       OR (v_item ->> 'unit_amount_paisa')::BIGINT < 0 THEN
      RAISE EXCEPTION
        'finance_create_invoice: item unit amount must be non-negative';
    END IF;
    v_unit := (v_item ->> 'unit_amount_paisa')::NUMERIC / 100;
    INSERT INTO public.invoice_items
      (id, tenant_id, invoice_id, fee_item_id, description,
       quantity, unit_amount)
    VALUES
      (COALESCE((v_item ->> 'id')::UUID, gen_random_uuid()),
       p_tenant_id, p_invoice_id,
       (v_item ->> 'fee_item_id')::UUID,
       btrim(v_item ->> 'description'), v_qty, v_unit)
    ON CONFLICT (id) DO NOTHING;
  END LOOP;

  -- Totals: the item trigger already recalculated on each insert, but
  -- recalculate once explicitly so the returned row is exact.
  PERFORM public.finance_recalc_invoice(p_invoice_id);

  SELECT to_jsonb(i) INTO v_out
    FROM public.invoices i WHERE i.id = p_invoice_id;
  RETURN v_out;
END;
$$;

COMMENT ON FUNCTION public.finance_create_invoice(
  UUID, UUID, UUID, UUID, TEXT, DATE, DATE, BIGINT, TEXT, UUID, JSONB
) IS
  '056: atomic invoice creation (REG-P2-043). Header + items in one '
  'transaction; integer paisa in, NUMERIC rupees in the tables; '
  'idempotent on the client-generated invoice id.';

REVOKE ALL ON FUNCTION
  public.finance_create_invoice(
    UUID, UUID, UUID, UUID, TEXT, DATE, DATE, BIGINT, TEXT, UUID, JSONB)
  FROM PUBLIC;
REVOKE ALL ON FUNCTION
  public.finance_create_invoice(
    UUID, UUID, UUID, UUID, TEXT, DATE, DATE, BIGINT, TEXT, UUID, JSONB)
  FROM anon;
GRANT EXECUTE ON FUNCTION
  public.finance_create_invoice(
    UUID, UUID, UUID, UUID, TEXT, DATE, DATE, BIGINT, TEXT, UUID, JSONB)
  TO authenticated;

INSERT INTO public.schema_migrations(version)
VALUES ('056_finance_create_invoice_atomic')
ON CONFLICT DO NOTHING;
