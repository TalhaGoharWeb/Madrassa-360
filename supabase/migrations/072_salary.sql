-- ═══════════════════════════════════════════════════════════════════
-- 072_salary.sql — Phase 14e: staff salary + payslip (tankhwah)
--
-- Design: a dedicated `salary_payments` table LINKED to a posted
-- finance `expenses` row (category 'salary'), rather than bolting
-- gross/deductions/month/staff onto `expenses` itself:
--   * salary needs fields expenses does not have (staff, salary
--     month, gross, advance/absence/other deductions, net) and a
--     payslip number;
--   * salary data is sensitive: RLS must let a staff member read
--     ONLY their own payslips (staff.user_id = auth.uid()) — that
--     clause cannot live on `expenses` without exposing every
--     other expense row's shape to the same policy surface.
-- The money still rides the canonical discipline unchanged: the
-- `salary_pay` RPC inserts the expense as draft, approves it
-- (finance.approve, 034 transition guard) and posts it, so
-- finance_post_expense_income writes the `transactions` ledger
-- row (kind=expense, category='salary', amount = NET paid) and
-- the posted expense is immutable. The salary_payments row is
-- inserted already-posted inside the same transaction; there is
-- no client write path to it at all (SELECT-only grant, RPC is
-- SECURITY DEFINER) — corrections are a void + new payment by a
-- future reversal flow, never an edit.
--
-- Duplicate-month guard: partial unique index on
-- (tenant_id, staff_id, salary_month) WHERE status='posted' —
-- paying the same staff twice for one month is blocked
-- server-side; the RPC checks first and raises a clear error,
-- the index is the race backstop.
--
-- Codes salary.view / salary.pay seeded with the 019 label
-- columns. Grants: finance holders (accountant, nazim_maliyat —
-- both hold finance.approve, which the approve step requires)
-- plus the "all tenant codes" tier (tenant_owner, tenant_admin,
-- mohtamim, naib_mohtamim). Existing tenants backfilled per
-- tenant role template (054 pattern); new tenants via
-- provision_role_templates (021).
--
-- No staff-attendance table exists, so absence deduction is a
-- manual amount with a note — never auto-invented. Advance
-- recovery is likewise a deduction-with-note in this phase (no
-- separate advance ledger).
--
-- This migration does not touch any function grants (065/066
-- posture preserved).
--
-- Idempotent: IF NOT EXISTS / DROP … IF EXISTS + CREATE /
-- ON CONFLICT DO NOTHING throughout. Safe to re-run.
-- ═══════════════════════════════════════════════════════════════════

-- ── composite-FK targets: staff / expenses (id, tenant_id) ──────
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint
                  WHERE conname = 'ux_staff_id_tenant') THEN
    ALTER TABLE public.staff
      ADD CONSTRAINT ux_staff_id_tenant UNIQUE (id, tenant_id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint
                  WHERE conname = 'ux_expenses_id_tenant') THEN
    ALTER TABLE public.expenses
      ADD CONSTRAINT ux_expenses_id_tenant UNIQUE (id, tenant_id);
  END IF;
END $$;

-- ── salary_payments ──────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.salary_payments (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         UUID NOT NULL
                      REFERENCES public.tenants(id) ON DELETE CASCADE,
  staff_id          UUID NOT NULL,
  expense_id        UUID,
  salary_month      TEXT NOT NULL
                      CHECK (salary_month ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'),
  gross_amount      NUMERIC(14,2) NOT NULL CHECK (gross_amount > 0),
  advance_deduction NUMERIC(14,2) NOT NULL DEFAULT 0
                      CHECK (advance_deduction >= 0),
  absence_deduction NUMERIC(14,2) NOT NULL DEFAULT 0
                      CHECK (absence_deduction >= 0),
  other_deduction   NUMERIC(14,2) NOT NULL DEFAULT 0
                      CHECK (other_deduction >= 0),
  deduction_note    TEXT,
  net_amount        NUMERIC(14,2) NOT NULL CHECK (net_amount > 0),
  method            TEXT NOT NULL DEFAULT 'cash'
                      CHECK (method IN
                        ('cash','bank_transfer','jazzcash',
                         'easypaisa','cheque','other')),
  paid_on           DATE NOT NULL DEFAULT CURRENT_DATE,
  status            TEXT NOT NULL DEFAULT 'posted'
                      CHECK (status IN ('draft','posted','void')),
  payslip_number    TEXT,
  notes             TEXT,
  idempotency_key   TEXT,
  recorded_by       UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  -- Net is derived, never free-typed: the row cannot disagree
  -- with its own gross/deductions.
  CONSTRAINT salary_payments_net_check CHECK (
    net_amount = gross_amount - advance_deduction
                 - absence_deduction - other_deduction),
  CONSTRAINT salary_payments_staff_fk
    FOREIGN KEY (staff_id, tenant_id)
    REFERENCES public.staff (id, tenant_id)
    ON DELETE RESTRICT,
  CONSTRAINT salary_payments_expense_fk
    FOREIGN KEY (expense_id, tenant_id)
    REFERENCES public.expenses (id, tenant_id)
    ON DELETE SET NULL (expense_id),
  CONSTRAINT ux_salary_payments_id_tenant UNIQUE (id, tenant_id),
  CONSTRAINT ux_salary_payslip UNIQUE (tenant_id, payslip_number)
);

-- One posted salary per staff per month.
CREATE UNIQUE INDEX IF NOT EXISTS ux_salary_posted_month
  ON public.salary_payments (tenant_id, staff_id, salary_month)
  WHERE status = 'posted';

CREATE UNIQUE INDEX IF NOT EXISTS ux_salary_idem
  ON public.salary_payments (tenant_id, idempotency_key)
  WHERE idempotency_key IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_salary_tenant_month
  ON public.salary_payments (tenant_id, salary_month DESC);
CREATE INDEX IF NOT EXISTS idx_salary_staff
  ON public.salary_payments (tenant_id, staff_id, salary_month DESC);

DROP TRIGGER IF EXISTS salary_payments_set_updated_at
  ON public.salary_payments;
CREATE TRIGGER salary_payments_set_updated_at
  BEFORE UPDATE ON public.salary_payments
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- Payslip number minted server-side (finance_fill_doc_numbers
-- pattern, 014/028): PAY-00000001 …
CREATE SEQUENCE IF NOT EXISTS public.finance_payslip_seq;

CREATE OR REPLACE FUNCTION public.salary_fill_payslip_number()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF NEW.payslip_number IS NULL OR btrim(NEW.payslip_number) = '' THEN
    NEW.payslip_number :=
      'PAY-' || lpad(nextval('public.finance_payslip_seq')::text, 8, '0');
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_salary_fill_payslip ON public.salary_payments;
CREATE TRIGGER trg_salary_fill_payslip
  BEFORE INSERT ON public.salary_payments
  FOR EACH ROW EXECUTE FUNCTION public.salary_fill_payslip_number();

-- ── permission codes ─────────────────────────────────────────────
INSERT INTO public.permissions
  (code, name, module, description, label_urdu, category_urdu, sort_order)
VALUES
  ('salary.view', 'View Salaries', 'salary',
   'Read staff salary payments and payslips',
   'تنخواہ دیکھنا', 'تنخواہ', 1),
  ('salary.pay', 'Pay Salaries', 'salary',
   'Pay staff salary and issue payslips',
   'تنخواہ ادا کرنا', 'تنخواہ', 2)
ON CONFLICT (code) DO NOTHING;

UPDATE public.permissions SET label_urdu = 'تنخواہ دیکھنا',
  category_urdu = 'تنخواہ', sort_order = 1 WHERE code = 'salary.view';
UPDATE public.permissions SET label_urdu = 'تنخواہ ادا کرنا',
  category_urdu = 'تنخواہ', sort_order = 2 WHERE code = 'salary.pay';

INSERT INTO public.role_permissions (role_id, permission_id)
SELECT r.id, p.id
  FROM public.roles r
 CROSS JOIN public.permissions p
 WHERE r.name IN ('tenant_owner', 'tenant_admin', 'mohtamim',
                  'naib_mohtamim', 'accountant', 'nazim_maliyat')
   AND p.code IN ('salary.view', 'salary.pay')
ON CONFLICT (role_id, permission_id) DO NOTHING;

INSERT INTO public.tenant_role_permissions (tenant_role_id, permission_id)
SELECT tr.id, p.id
  FROM public.tenant_roles tr
  JOIN public.roles r             ON r.name = tr.template_key
  JOIN public.role_permissions rp ON rp.role_id = r.id
  JOIN public.permissions p       ON p.id = rp.permission_id
 WHERE p.code IN ('salary.view', 'salary.pay')
ON CONFLICT (tenant_role_id, permission_id) DO NOTHING;

-- ── RLS: salary_payments (sensitive) ─────────────────────────────
-- SELECT: salary.view holders, or the staff member themselves
-- (staff.user_id link). No INSERT/UPDATE/DELETE policy or grant:
-- the salary_pay RPC (SECURITY DEFINER) is the only write path.
ALTER TABLE public.salary_payments ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.salary_payments FROM PUBLIC, anon;
GRANT SELECT ON public.salary_payments TO authenticated;

DROP POLICY IF EXISTS salary_payments_select_tenant
  ON public.salary_payments;
CREATE POLICY salary_payments_select_tenant ON public.salary_payments
  FOR SELECT USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(salary_payments.tenant_id)
        AND (public.tenant_has_permission(
               salary_payments.tenant_id, 'salary.view')
             OR EXISTS (
               SELECT 1 FROM public.staff s
                WHERE s.id = salary_payments.staff_id
                  AND s.tenant_id = salary_payments.tenant_id
                  AND s.user_id = auth.uid())))
  );

-- ── salary_pay RPC (donation_record pattern, 070) ────────────────
CREATE OR REPLACE FUNCTION public.salary_pay(
  p_tenant_id        UUID,
  p_staff_id         UUID,
  p_salary_month     TEXT,
  p_gross_paisa      BIGINT,
  p_advance_paisa    BIGINT DEFAULT 0,
  p_absence_paisa    BIGINT DEFAULT 0,
  p_other_paisa      BIGINT DEFAULT 0,
  p_deduction_note   TEXT DEFAULT NULL,
  p_method           TEXT DEFAULT 'cash',
  p_paid_on          DATE DEFAULT CURRENT_DATE,
  p_notes            TEXT DEFAULT NULL,
  p_idempotency_key  TEXT DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_key       TEXT;
  v_existing  RECORD;
  v_staff     RECORD;
  v_gross     NUMERIC(14,2);
  v_advance   NUMERIC(14,2);
  v_absence   NUMERIC(14,2);
  v_other     NUMERIC(14,2);
  v_net       NUMERIC(14,2);
  v_expense_id UUID;
  v_salary_id UUID;
  v_payslip   TEXT;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'salary_pay: not authenticated';
  END IF;
  IF NOT public.is_tenant_member(p_tenant_id) THEN
    RAISE EXCEPTION 'salary_pay: not an active member of tenant';
  END IF;
  IF NOT public.tenant_has_permission(p_tenant_id, 'salary.pay') THEN
    RAISE EXCEPTION 'salary_pay: missing salary.pay permission';
  END IF;
  -- The expense draft→approved step is guarded by finance.approve
  -- (034); check up front with a clear error (070 pattern).
  IF NOT public.tenant_has_permission(p_tenant_id, 'finance.approve') THEN
    RAISE EXCEPTION 'salary_pay: missing finance.approve permission';
  END IF;

  IF p_salary_month IS NULL
     OR p_salary_month !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' THEN
    RAISE EXCEPTION 'salary_pay: salary month must be YYYY-MM';
  END IF;
  IF p_gross_paisa IS NULL OR p_gross_paisa <= 0 THEN
    RAISE EXCEPTION 'salary_pay: gross salary must be positive';
  END IF;
  IF COALESCE(p_advance_paisa, 0) < 0
     OR COALESCE(p_absence_paisa, 0) < 0
     OR COALESCE(p_other_paisa, 0) < 0 THEN
    RAISE EXCEPTION 'salary_pay: deductions cannot be negative';
  END IF;
  IF p_method IS NULL OR p_method NOT IN
       ('cash','bank_transfer','jazzcash','easypaisa','cheque','other') THEN
    RAISE EXCEPTION 'salary_pay: unknown method %', p_method;
  END IF;

  v_gross   := p_gross_paisa::NUMERIC / 100;
  v_advance := COALESCE(p_advance_paisa, 0)::NUMERIC / 100;
  v_absence := COALESCE(p_absence_paisa, 0)::NUMERIC / 100;
  v_other   := COALESCE(p_other_paisa, 0)::NUMERIC / 100;
  v_net     := v_gross - v_advance - v_absence - v_other;
  IF v_net <= 0 THEN
    RAISE EXCEPTION 'salary_pay: deductions meet or exceed gross salary';
  END IF;
  v_key := NULLIF(btrim(p_idempotency_key), '');

  -- Staff must belong to this tenant (composite FK is backstop).
  SELECT s.id, s.name, s.designation INTO v_staff
    FROM public.staff s
   WHERE s.id = p_staff_id AND s.tenant_id = p_tenant_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'salary_pay: staff % not found in tenant', p_staff_id;
  END IF;

  -- Idempotency: a retried attempt returns the original row.
  IF v_key IS NOT NULL THEN
    SELECT sp.id, sp.payslip_number, sp.expense_id, sp.status
      INTO v_existing
      FROM public.salary_payments sp
     WHERE sp.tenant_id = p_tenant_id
       AND sp.idempotency_key = v_key
     LIMIT 1;
    IF FOUND THEN
      RETURN jsonb_build_object(
        'id', v_existing.id,
        'payslip_number', v_existing.payslip_number,
        'expense_id', v_existing.expense_id,
        'status', v_existing.status,
        'already_existed', true);
    END IF;
  END IF;

  -- Duplicate month: clear error before the partial unique index.
  IF EXISTS (SELECT 1 FROM public.salary_payments sp
              WHERE sp.tenant_id = p_tenant_id
                AND sp.staff_id = p_staff_id
                AND sp.salary_month = p_salary_month
                AND sp.status = 'posted') THEN
    RAISE EXCEPTION
      'salary_pay: salary already paid for this staff and month';
  END IF;

  -- Expense draft → approved → posted (ledger row via
  -- finance_post_expense_income: kind=expense, category='salary',
  -- amount = net). Recipient/description carry staff + month so
  -- the ledger stays readable without joining salary_payments.
  INSERT INTO public.expenses
    (tenant_id, category, recipient, amount, expense_date,
     description, status, idempotency_key, created_by)
  VALUES
    (p_tenant_id, 'salary', v_staff.name, v_net,
     COALESCE(p_paid_on, CURRENT_DATE),
     'تنخواہ ' || p_salary_month || ' — ' || v_staff.name,
     'draft', v_key, auth.uid())
  RETURNING id INTO v_expense_id;

  UPDATE public.expenses
     SET status = 'approved', approved_by = auth.uid(),
         updated_at = now()
   WHERE id = v_expense_id;

  UPDATE public.expenses
     SET status = 'posted', updated_at = now()
   WHERE id = v_expense_id;

  -- A concurrent duplicate (same key, or same staff+month) hits a
  -- unique index here and aborts the whole RPC transaction —
  -- including the expense above — so no orphan ledger row can
  -- survive. The client retry with the same idempotency key then
  -- returns the winner via the check at the top.
  INSERT INTO public.salary_payments
    (tenant_id, staff_id, expense_id, salary_month,
     gross_amount, advance_deduction, absence_deduction,
     other_deduction, deduction_note, net_amount, method,
     paid_on, status, notes, idempotency_key, recorded_by)
  VALUES
    (p_tenant_id, p_staff_id, v_expense_id, p_salary_month,
     v_gross, v_advance, v_absence, v_other,
     NULLIF(btrim(p_deduction_note), ''), v_net, p_method,
     COALESCE(p_paid_on, CURRENT_DATE), 'posted',
     NULLIF(btrim(p_notes), ''), v_key, auth.uid())
  RETURNING id, payslip_number INTO v_salary_id, v_payslip;

  RETURN jsonb_build_object(
    'id', v_salary_id,
    'payslip_number', v_payslip,
    'expense_id', v_expense_id,
    'status', 'posted',
    'already_existed', false);
END;
$$;

REVOKE ALL ON FUNCTION public.salary_pay(
  UUID, UUID, TEXT, BIGINT, BIGINT, BIGINT, BIGINT, TEXT, TEXT,
  DATE, TEXT, TEXT)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.salary_pay(
  UUID, UUID, TEXT, BIGINT, BIGINT, BIGINT, BIGINT, TEXT, TEXT,
  DATE, TEXT, TEXT)
  TO authenticated;

COMMENT ON FUNCTION public.salary_pay(
  UUID, UUID, TEXT, BIGINT, BIGINT, BIGINT, BIGINT, TEXT, TEXT,
  DATE, TEXT, TEXT) IS
  '072: atomic salary payment — expense draft→approved→posted '
  '(ledger row category=salary, amount=net) + salary_payments '
  'row with server-minted payslip number, one transaction, '
  'idempotent on p_idempotency_key, duplicate month blocked.';

-- ── ledger ───────────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version) VALUES ('072_salary')
ON CONFLICT DO NOTHING;
