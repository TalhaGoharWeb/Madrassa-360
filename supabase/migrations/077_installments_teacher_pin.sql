-- ═══════════════════════════════════════════════════════════════════
-- 077_installments_teacher_pin.sql — Phase 15c
--
-- PART A — fee installment plans (قسطیں).
-- A plan is a SCHEDULE layer over the existing fee rows, never a
-- second ledger: dues still come only from public.fees
-- (amount_due - amount_paid, the 14c truthfulness rule). The plan
-- stores the outstanding total it was created for plus
-- baseline_paid_paisa (sum of the student's fees.amount_paid at
-- creation); progress = current sum(amount_paid) - baseline,
-- clamped to [0, total], allocated oldest-installment-first in the
-- client. Payments therefore can never be double-counted: the
-- plan reads the same amount_paid the dues list reads.
--
--   fee_installment_plans  one active plan per student (partial
--                          unique), status active/cancelled/completed
--   fee_installments       seq, amount_paisa, due_on (schedule only;
--                          paid state is derived, never stored)
--
-- RLS mirrors fees: SELECT fees.view OR fees.collect OR guardian of
-- the student (069 is_guardian_of — parent sees own child's plan);
-- INSERT/UPDATE fees.collect (the role that collects money agrees
-- the schedule). No DELETE: cancelling a plan is a status update,
-- history stays. Composite FKs (068/070 pattern) block cross-tenant
-- student/plan links. No new permission codes: fees.view /
-- fees.collect already describe exactly this surface.
--
-- PART B — teacher PIN enable flag only.
-- The PIN itself is DEVICE-LOCAL by design (see
-- lib/core/teacher_pin/teacher_pin.dart): staff SELECT is row-level
-- (007), so a pin_hash column on staff would be readable by every
-- staff.view holder and would ride the sync envelope to every
-- device. A 4-digit PIN hash exposed that way is brute-forceable
-- offline in milliseconds. The only server state is the tenant
-- on/off switch below (tenant_settings: member read / tenant-admin
-- write, 004). PIN verification is device-local attribution, NOT a
-- security boundary; server RLS stays bound to the logged-in
-- account.
--
-- Idempotent throughout. Function grants untouched (065/066).
-- ═══════════════════════════════════════════════════════════════════

CREATE UNIQUE INDEX IF NOT EXISTS ux_students_id_tenant
  ON public.students (id, tenant_id);

-- ── Part A tables ────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.fee_installment_plans (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id           UUID NOT NULL REFERENCES public.tenants(id)
                        ON DELETE CASCADE,
  student_id          UUID NOT NULL,
  total_paisa         BIGINT NOT NULL CHECK (total_paisa > 0),
  baseline_paid_paisa BIGINT NOT NULL DEFAULT 0
                        CHECK (baseline_paid_paisa >= 0),
  installment_count   INT NOT NULL
                        CHECK (installment_count BETWEEN 1 AND 60),
  status              TEXT NOT NULL DEFAULT 'active'
                        CHECK (status IN ('active','cancelled','completed')),
  note                TEXT,
  created_by          UUID,
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT fee_installment_plans_id_tenant_unique
    UNIQUE (id, tenant_id),
  CONSTRAINT fee_installment_plans_student_tenant_fk
    FOREIGN KEY (student_id, tenant_id)
    REFERENCES public.students (id, tenant_id) ON DELETE CASCADE
);

-- One ACTIVE plan per student; cancelled/completed history unlimited.
CREATE UNIQUE INDEX IF NOT EXISTS ux_fee_installment_plans_active_student
  ON public.fee_installment_plans (tenant_id, student_id)
  WHERE status = 'active';

CREATE TABLE IF NOT EXISTS public.fee_installments (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id    UUID NOT NULL REFERENCES public.tenants(id)
                 ON DELETE CASCADE,
  plan_id      UUID NOT NULL,
  seq          INT NOT NULL CHECK (seq >= 1),
  amount_paisa BIGINT NOT NULL CHECK (amount_paisa > 0),
  due_on       DATE NOT NULL,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT ux_fee_installments_plan_seq UNIQUE (plan_id, seq),
  CONSTRAINT fee_installments_plan_tenant_fk
    FOREIGN KEY (plan_id, tenant_id)
    REFERENCES public.fee_installment_plans (id, tenant_id)
    ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_fee_installment_plans_tenant_student
  ON public.fee_installment_plans (tenant_id, student_id, status);
CREATE INDEX IF NOT EXISTS idx_fee_installments_tenant_due
  ON public.fee_installments (tenant_id, due_on);

DROP TRIGGER IF EXISTS fee_installment_plans_set_updated_at
  ON public.fee_installment_plans;
CREATE TRIGGER fee_installment_plans_set_updated_at
  BEFORE UPDATE ON public.fee_installment_plans
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DROP TRIGGER IF EXISTS fee_installments_set_updated_at
  ON public.fee_installments;
CREATE TRIGGER fee_installments_set_updated_at
  BEFORE UPDATE ON public.fee_installments
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ── Part A RLS ───────────────────────────────────────────────────
ALTER TABLE public.fee_installment_plans ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.fee_installments      ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.fee_installment_plans FROM PUBLIC, anon;
REVOKE ALL ON public.fee_installments      FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE ON public.fee_installment_plans
  TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.fee_installments
  TO authenticated;

DROP POLICY IF EXISTS fee_installment_plans_select_tenant
  ON public.fee_installment_plans;
CREATE POLICY fee_installment_plans_select_tenant
  ON public.fee_installment_plans
  FOR SELECT USING (
    public.is_platform_admin()
    OR (
      public.is_tenant_member(fee_installment_plans.tenant_id)
      AND (
        public.tenant_has_permission(
          fee_installment_plans.tenant_id, 'fees.view')
        OR public.tenant_has_permission(
          fee_installment_plans.tenant_id, 'fees.collect')
        OR public.is_guardian_of(
          fee_installment_plans.tenant_id,
          fee_installment_plans.student_id)
      )
    )
  );
DROP POLICY IF EXISTS fee_installment_plans_insert_tenant
  ON public.fee_installment_plans;
CREATE POLICY fee_installment_plans_insert_tenant
  ON public.fee_installment_plans
  FOR INSERT WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(fee_installment_plans.tenant_id)
        AND public.tenant_has_permission(
          fee_installment_plans.tenant_id, 'fees.collect'))
  );
DROP POLICY IF EXISTS fee_installment_plans_update_tenant
  ON public.fee_installment_plans;
CREATE POLICY fee_installment_plans_update_tenant
  ON public.fee_installment_plans
  FOR UPDATE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(fee_installment_plans.tenant_id)
        AND public.tenant_has_permission(
          fee_installment_plans.tenant_id, 'fees.collect'))
  ) WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(fee_installment_plans.tenant_id)
        AND public.tenant_has_permission(
          fee_installment_plans.tenant_id, 'fees.collect'))
  );

-- Installments inherit the plan's visibility (EXISTS on the plan,
-- whose own RLS would also apply to a direct query).
DROP POLICY IF EXISTS fee_installments_select_tenant
  ON public.fee_installments;
CREATE POLICY fee_installments_select_tenant
  ON public.fee_installments
  FOR SELECT USING (
    public.is_platform_admin()
    OR EXISTS (
      SELECT 1 FROM public.fee_installment_plans p
      WHERE p.id = fee_installments.plan_id
        AND p.tenant_id = fee_installments.tenant_id
        AND public.is_tenant_member(p.tenant_id)
        AND (
          public.tenant_has_permission(p.tenant_id, 'fees.view')
          OR public.tenant_has_permission(p.tenant_id, 'fees.collect')
          OR public.is_guardian_of(p.tenant_id, p.student_id)
        )
    )
  );
DROP POLICY IF EXISTS fee_installments_insert_tenant
  ON public.fee_installments;
CREATE POLICY fee_installments_insert_tenant
  ON public.fee_installments
  FOR INSERT WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(fee_installments.tenant_id)
        AND public.tenant_has_permission(
          fee_installments.tenant_id, 'fees.collect'))
  );
DROP POLICY IF EXISTS fee_installments_update_tenant
  ON public.fee_installments;
CREATE POLICY fee_installments_update_tenant
  ON public.fee_installments
  FOR UPDATE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(fee_installments.tenant_id)
        AND public.tenant_has_permission(
          fee_installments.tenant_id, 'fees.collect'))
  ) WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(fee_installments.tenant_id)
        AND public.tenant_has_permission(
          fee_installments.tenant_id, 'fees.collect'))
  );

-- ── Part B: tenant on/off switch (PINs stay device-local) ───────
ALTER TABLE public.tenant_settings
  ADD COLUMN IF NOT EXISTS teacher_pin_enabled BOOLEAN NOT NULL
  DEFAULT FALSE;

-- ── ledger ───────────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version)
VALUES ('077_installments_teacher_pin')
ON CONFLICT DO NOTHING;
