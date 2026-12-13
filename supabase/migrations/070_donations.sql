-- ═══════════════════════════════════════════════════════════════════
-- 070_donations.sql — Phase 14b: donations module (atiyaat)
--
-- Design: donations EXTEND the existing finance `income` table
-- (014) instead of a side table, so every rupee rides the canonical
-- discipline unchanged:
--   draft → approved (finance.approve, 034 transition guard)
--         → posted (finance_post_expense_income trigger writes the
--           `transactions` ledger row, category = source_type)
--   receipt_number minted server-side by
--   trg_income_fill_doc_numbers (028); posted rows immutable;
--   audit rows by the finance audit triggers.
--
-- Fund separation: `income.source_type` IS the fund. This migration
-- widens its CHECK with 'fitrana' and 'construction'; the existing
-- values map to funds as:
--   zakat    → زکوٰۃ        sadqa    → صدقہ
--   fitrana  → فطرہ          donation → چندہ / عمومی عطیہ
--   construction → تعمیر     other    → دیگر
-- ('fee' stays reserved for fee income and is never a donation
-- fund.) Because the posting trigger copies source_type into the
-- ledger category, zakat/fitrana stay separable in every report —
-- they are amanat with restricted use and must never be silently
-- mixed into general income.
--
-- New here:
--   * donors table (name/phone/address/notes) with a partial
--     unique index on (tenant_id, phone) as the duplicate guard.
--   * income.donor_id (composite FK (donor_id, tenant_id) →
--     donors(id, tenant_id), the 068 pattern — income is a
--     sync_apply entity, so a cross-tenant donor link must be
--     blocked structurally, not by policy alone) and income.method
--     (cash/bank_transfer/jazzcash/easypaisa/cheque/other, the
--     PaymentMethod values). income.idempotency_key + ux_income_idem
--     already exist (042).
--   * donation_record(...) RPC — the atomic recording path,
--     mirroring fee_apply_payment (048/053): auth + membership +
--     donations.record + finance.approve checked server-side,
--     donor resolved/created, income inserted as draft, approved,
--     posted — one transaction, idempotent on the client key.
--     Recording therefore requires connectivity (same honest limit
--     as the fee RPC and the daily-records modules); there is no
--     offline queue for donations in this phase.
--   * Permission codes donations.view / donations.record, seeded
--     with the 019 label columns (label_urdu is NOT NULL).
--     Grants: the finance-holding roles (accountant,
--     nazim_maliyat — both hold finance.create + finance.approve,
--     which the approve step requires) plus the "all tenant codes"
--     tier (tenant_owner, tenant_admin, mohtamim, naib_mohtamim).
--     Existing tenants backfilled per tenant role template (054
--     pattern); new tenants via provision_role_templates (021).
--   * RLS: donors gated on donations.* (finance.view may also
--     read); income SELECT widened so a donations.view holder who
--     lacks finance.view sees donation-fund rows only — never fee
--     income. No DELETE policy/grant on donors (default deny).
--
-- This migration does not touch any function grants (065/066
-- posture preserved: authenticated keeps EXECUTE on
-- tenant_has_permission / scope_allows / result_class_id only).
--
-- Idempotent: IF NOT EXISTS / DROP … IF EXISTS + CREATE /
-- ON CONFLICT DO NOTHING throughout. Safe to re-run.
-- ═══════════════════════════════════════════════════════════════════

-- ── donors ───────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.donors (
  id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id  UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name       TEXT NOT NULL CHECK (btrim(name) <> ''),
  phone      TEXT,
  address    TEXT,
  notes      TEXT,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  -- Composite-FK target for income(donor_id, tenant_id).
  CONSTRAINT ux_donors_id_tenant UNIQUE (id, tenant_id)
);

-- Duplicate guard: one donor row per phone number per tenant
-- (rows without a phone are unconstrained).
CREATE UNIQUE INDEX IF NOT EXISTS ux_donors_tenant_phone
  ON public.donors (tenant_id, phone)
  WHERE phone IS NOT NULL AND btrim(phone) <> '';

CREATE INDEX IF NOT EXISTS idx_donors_tenant
  ON public.donors (tenant_id, name);

DROP TRIGGER IF EXISTS donors_set_updated_at ON public.donors;
CREATE TRIGGER donors_set_updated_at
  BEFORE UPDATE ON public.donors
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ── income: donor link + method + widened fund check ────────────
ALTER TABLE public.income
  ADD COLUMN IF NOT EXISTS donor_id UUID;
ALTER TABLE public.income
  ADD COLUMN IF NOT EXISTS method TEXT;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint
                  WHERE conname = 'income_donor_tenant_fk') THEN
    ALTER TABLE public.income
      ADD CONSTRAINT income_donor_tenant_fk
      FOREIGN KEY (donor_id, tenant_id)
      REFERENCES public.donors (id, tenant_id)
      ON DELETE SET NULL (donor_id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint
                  WHERE conname = 'income_method_check') THEN
    ALTER TABLE public.income
      ADD CONSTRAINT income_method_check
      CHECK (method IS NULL OR method IN
        ('cash','bank_transfer','jazzcash','easypaisa','cheque','other'));
  END IF;
END $$;

-- Widen the fund (source_type) CHECK: drop whatever CHECK currently
-- constrains source_type (014 created it inline, name unknown on
-- retrofitted databases) and re-add the widened set.
DO $$
DECLARE
  c RECORD;
BEGIN
  FOR c IN
    SELECT conname FROM pg_constraint
     WHERE conrelid = 'public.income'::regclass
       AND contype = 'c'
       AND pg_get_constraintdef(oid) LIKE '%source_type%'
  LOOP
    EXECUTE format('ALTER TABLE public.income DROP CONSTRAINT %I', c.conname);
  END LOOP;
  ALTER TABLE public.income
    ADD CONSTRAINT income_source_type_check
    CHECK (source_type IN
      ('donation','zakat','sadqa','fitrana','construction','fee','other'));
END $$;

CREATE INDEX IF NOT EXISTS idx_income_donor
  ON public.income (tenant_id, donor_id)
  WHERE donor_id IS NOT NULL;

-- ── permission codes ─────────────────────────────────────────────
INSERT INTO public.permissions
  (code, name, module, description, label_urdu, category_urdu, sort_order)
VALUES
  ('donations.view',   'View Donations',   'donations',
   'Read donors and donation records',
   'عطیات دیکھنا', 'عطیات', 1),
  ('donations.record', 'Record Donations', 'donations',
   'Record donations and manage donors',
   'عطیات درج کرنا', 'عطیات', 2)
ON CONFLICT (code) DO NOTHING;

-- Label backfill safety net (054 pattern).
UPDATE public.permissions SET label_urdu = 'عطیات دیکھنا',
  category_urdu = 'عطیات', sort_order = 1 WHERE code = 'donations.view';
UPDATE public.permissions SET label_urdu = 'عطیات درج کرنا',
  category_urdu = 'عطیات', sort_order = 2 WHERE code = 'donations.record';

-- Global grants: "all tenant codes" tier + finance holders.
INSERT INTO public.role_permissions (role_id, permission_id)
SELECT r.id, p.id
  FROM public.roles r
 CROSS JOIN public.permissions p
 WHERE r.name IN ('tenant_owner', 'tenant_admin', 'mohtamim',
                  'naib_mohtamim', 'accountant', 'nazim_maliyat')
   AND p.code IN ('donations.view', 'donations.record')
ON CONFLICT (role_id, permission_id) DO NOTHING;

-- Per-tenant backfill (054 pattern): existing tenants resolve
-- permissions through tenant_role_permissions.
INSERT INTO public.tenant_role_permissions (tenant_role_id, permission_id)
SELECT tr.id, p.id
  FROM public.tenant_roles tr
  JOIN public.roles r             ON r.name = tr.template_key
  JOIN public.role_permissions rp ON rp.role_id = r.id
  JOIN public.permissions p       ON p.id = rp.permission_id
 WHERE p.code IN ('donations.view', 'donations.record')
ON CONFLICT (tenant_role_id, permission_id) DO NOTHING;

-- ── RLS: donors ──────────────────────────────────────────────────
ALTER TABLE public.donors ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.donors FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE ON public.donors TO authenticated;

DROP POLICY IF EXISTS donors_select_tenant ON public.donors;
CREATE POLICY donors_select_tenant ON public.donors
  FOR SELECT USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(donors.tenant_id)
        AND (public.tenant_has_permission(donors.tenant_id, 'donations.view')
             OR public.tenant_has_permission(donors.tenant_id, 'finance.view')))
  );

DROP POLICY IF EXISTS donors_insert_tenant ON public.donors;
CREATE POLICY donors_insert_tenant ON public.donors
  FOR INSERT WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(donors.tenant_id)
        AND public.tenant_has_permission(donors.tenant_id, 'donations.record'))
  );

DROP POLICY IF EXISTS donors_update_tenant ON public.donors;
CREATE POLICY donors_update_tenant ON public.donors
  FOR UPDATE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(donors.tenant_id)
        AND public.tenant_has_permission(donors.tenant_id, 'donations.record'))
  ) WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(donors.tenant_id)
        AND public.tenant_has_permission(donors.tenant_id, 'donations.record'))
  );

-- ── RLS: income SELECT widened for donations.view ───────────────
-- A donations.view holder without finance.view sees donation-fund
-- rows only; fee income stays finance.view-only.
DROP POLICY IF EXISTS "income_select_tenant" ON public.income;
CREATE POLICY "income_select_tenant" ON public.income FOR SELECT USING (
  public.is_platform_admin()
  OR (public.is_tenant_member(income.tenant_id)
      AND (public.tenant_has_permission(income.tenant_id, 'finance.view')
           OR (public.tenant_has_permission(income.tenant_id, 'donations.view')
               AND income.source_type IN
                 ('donation','zakat','sadqa','fitrana','construction','other'))))
);

-- ── donation_record RPC (fee_apply_payment pattern, 048/053) ────
CREATE OR REPLACE FUNCTION public.donation_record(
  p_tenant_id       UUID,
  p_fund_type       TEXT,
  p_amount_paisa    BIGINT,
  p_method          TEXT DEFAULT 'cash',
  p_received_on     DATE DEFAULT CURRENT_DATE,
  p_donor_id        UUID DEFAULT NULL,
  p_donor_name      TEXT DEFAULT NULL,
  p_donor_phone     TEXT DEFAULT NULL,
  p_donor_address   TEXT DEFAULT NULL,
  p_anonymous       BOOLEAN DEFAULT FALSE,
  p_notes           TEXT DEFAULT NULL,
  p_idempotency_key TEXT DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_amount   NUMERIC(14,2);
  v_key      TEXT;
  v_existing RECORD;
  v_donor_id UUID;
  v_donor_name TEXT;
  v_income_id UUID;
  v_receipt  TEXT;
BEGIN
  -- ── auth: authenticated + active member + donations.record.
  --    finance.approve is also required: the draft→approved step
  --    is guarded by it (034), so check up front with a clear
  --    error instead of failing mid-flow. ──
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'donation_record: not authenticated';
  END IF;
  IF NOT public.is_tenant_member(p_tenant_id) THEN
    RAISE EXCEPTION 'donation_record: not an active member of tenant';
  END IF;
  IF NOT public.tenant_has_permission(p_tenant_id, 'donations.record') THEN
    RAISE EXCEPTION 'donation_record: missing donations.record permission';
  END IF;
  IF NOT public.tenant_has_permission(p_tenant_id, 'finance.approve') THEN
    RAISE EXCEPTION 'donation_record: missing finance.approve permission';
  END IF;

  IF p_fund_type IS NULL OR p_fund_type NOT IN
       ('donation','zakat','sadqa','fitrana','construction','other') THEN
    RAISE EXCEPTION 'donation_record: unknown fund type %', p_fund_type;
  END IF;
  IF p_amount_paisa IS NULL OR p_amount_paisa <= 0 THEN
    RAISE EXCEPTION 'donation_record: amount must be positive';
  END IF;
  IF p_method IS NULL OR p_method NOT IN
       ('cash','bank_transfer','jazzcash','easypaisa','cheque','other') THEN
    RAISE EXCEPTION 'donation_record: unknown method %', p_method;
  END IF;
  -- Integer paisa in, NUMERIC(14,2) rupees in the ledger.
  v_amount := p_amount_paisa::NUMERIC / 100;
  v_key := NULLIF(btrim(p_idempotency_key), '');

  -- ── idempotency: a retried attempt returns the original row ──
  IF v_key IS NOT NULL THEN
    SELECT i.id, i.receipt_number, i.donor_id, i.status INTO v_existing
      FROM public.income i
     WHERE i.tenant_id = p_tenant_id
       AND i.idempotency_key = v_key
     LIMIT 1;
    IF FOUND THEN
      RETURN jsonb_build_object(
        'id', v_existing.id,
        'receipt_number', v_existing.receipt_number,
        'donor_id', v_existing.donor_id,
        'status', v_existing.status,
        'already_existed', true);
    END IF;
  END IF;

  -- ── donor resolution ──
  IF COALESCE(p_anonymous, FALSE) THEN
    v_donor_id := NULL;
    v_donor_name := NULL;
  ELSIF p_donor_id IS NOT NULL THEN
    SELECT d.id, d.name INTO v_donor_id, v_donor_name
      FROM public.donors d
     WHERE d.id = p_donor_id AND d.tenant_id = p_tenant_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'donation_record: donor % not found in tenant', p_donor_id;
    END IF;
  ELSIF NULLIF(btrim(p_donor_name), '') IS NOT NULL THEN
    -- Reuse by phone when present (the partial unique index is
    -- the backstop); otherwise create the donor inline.
    IF NULLIF(btrim(p_donor_phone), '') IS NOT NULL THEN
      SELECT d.id, d.name INTO v_donor_id, v_donor_name
        FROM public.donors d
       WHERE d.tenant_id = p_tenant_id
         AND d.phone = btrim(p_donor_phone)
       LIMIT 1;
    END IF;
    IF v_donor_id IS NULL THEN
      INSERT INTO public.donors (tenant_id, name, phone, address, created_by)
      VALUES (p_tenant_id, btrim(p_donor_name),
              NULLIF(btrim(p_donor_phone), ''),
              NULLIF(btrim(p_donor_address), ''), auth.uid())
      RETURNING id, name INTO v_donor_id, v_donor_name;
    END IF;
  ELSE
    RAISE EXCEPTION 'donation_record: donor name or anonymous is required';
  END IF;

  -- ── insert draft → approve → post, one transaction (053) ──
  BEGIN
    INSERT INTO public.income
      (tenant_id, source_type, donor_id, donor_name, amount, method,
       received_date, description, status, idempotency_key, created_by)
    VALUES
      (p_tenant_id, p_fund_type, v_donor_id, v_donor_name, v_amount,
       p_method, COALESCE(p_received_on, CURRENT_DATE),
       NULLIF(btrim(p_notes), ''), 'draft', v_key, auth.uid())
    RETURNING id, receipt_number INTO v_income_id, v_receipt;
  EXCEPTION WHEN unique_violation THEN
    -- Concurrent retry with the same idempotency key won the race:
    -- return the winner instead of erroring (ux_income_idem, 042).
    IF v_key IS NULL THEN RAISE; END IF;
    SELECT i.id, i.receipt_number, i.donor_id, i.status INTO v_existing
      FROM public.income i
     WHERE i.tenant_id = p_tenant_id
       AND i.idempotency_key = v_key
     LIMIT 1;
    IF NOT FOUND THEN RAISE; END IF;
    RETURN jsonb_build_object(
      'id', v_existing.id,
      'receipt_number', v_existing.receipt_number,
      'donor_id', v_existing.donor_id,
      'status', v_existing.status,
      'already_existed', true);
  END;

  UPDATE public.income
     SET status = 'approved', approved_by = auth.uid(), updated_at = now()
   WHERE id = v_income_id;

  -- Fires trg_income_post → finance_post_expense_income: writes
  -- the canonical ledger row (kind=income, category=fund).
  UPDATE public.income
     SET status = 'posted', updated_at = now()
   WHERE id = v_income_id;

  RETURN jsonb_build_object(
    'id', v_income_id,
    'receipt_number', v_receipt,
    'donor_id', v_donor_id,
    'status', 'posted',
    'already_existed', false);
END;
$$;

REVOKE ALL ON FUNCTION public.donation_record(
  UUID, TEXT, BIGINT, TEXT, DATE, UUID, TEXT, TEXT, TEXT, BOOLEAN, TEXT, TEXT)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.donation_record(
  UUID, TEXT, BIGINT, TEXT, DATE, UUID, TEXT, TEXT, TEXT, BOOLEAN, TEXT, TEXT)
  TO authenticated;

COMMENT ON FUNCTION public.donation_record(
  UUID, TEXT, BIGINT, TEXT, DATE, UUID, TEXT, TEXT, TEXT, BOOLEAN, TEXT, TEXT) IS
  '070: atomic donation recording — donor resolve/create + income '
  'draft→approved→posted in one transaction (ledger row via the '
  '014/034 posting trigger), idempotent on p_idempotency_key.';

-- ── ledger ───────────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version) VALUES ('070_donations')
ON CONFLICT DO NOTHING;
