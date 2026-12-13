-- ═══════════════════════════════════════════════════════════════
-- Madrasa-360 SaaS — Migration 082: Wave B performance aggregates
-- (deep audit 2026-12-13, Area 4: PERF-C1, PERF-C2, PERF-C3, PERF-H3)
--
-- The dashboard, fee summary, finance hub and accountant overview
-- used to download whole fee/payment/ledger histories to the phone
-- and fold them client-side (dashboard twice: dashboardStats paging
-- all fees + allFeesProvider again). Headcounts were full ID lists,
-- silently capped at PostgREST's 1,000-row response limit. These
-- SECURITY INVOKER aggregate RPCs compute the same numbers on the
-- server in one bounded response; RLS on the underlying tables is
-- the enforcement point exactly as for the direct selects they
-- replace (a caller who could not read fees gets zeros, a caller
-- naming another tenant gets zeros — never another tenant's data).
--
-- Money truth (14c dues lesson, preserved exactly):
--   * pending/dues come from fees.amount_due - fees.amount_paid;
--   * "collected" comes ONLY from POSTED payments rows — fee-row
--     amount_paid never contributes (REG-P3-039 / REG-P2-025);
--   * invoices.total is already net of discount (generated column)
--     and is NOT re-summed here — no double-counting path exists;
--   * soft-deleted rows (deleted_at) are excluded everywhere —
--     the old client reads forgot this on fees/finance tables, so
--     a deleted fee row still counted towards dues.
--
-- 065/066 posture preserved: this migration does not touch
-- user_effective_permission / user_code_denied /
-- user_is_tenant_admin (stay revoked from authenticated).
-- New functions: EXECUTE revoked from PUBLIC/anon, granted to
-- authenticated (the Dart client calls them with a user session).
--
-- Idempotent: CREATE OR REPLACE functions, CREATE INDEX IF NOT
-- EXISTS, schema_migrations ON CONFLICT DO NOTHING.
--
-- CORRECTION (Wave C, 2026-12-14): live public.fees has NO status
-- column (first live apply failed HTTP 400; staging passed only
-- because its legacy preamble table has one). Fee status is
-- client-derived and is derived here in SQL with identical
-- semantics (FeeRecordView/collect-fee): remaining <= 0 -> paid
-- (incl. amount_due = 0); else due_date < today -> past_due
-- (overdue outranks partial, as in chipKind); else amount_paid
-- > 0 -> partial; else pending.
-- ═══════════════════════════════════════════════════════════════

BEGIN;

-- ── 1. Dashboard / fee-summary aggregates ───────────────────────
-- One call replaces: dashboardStats' paged fees + paged payments
-- reads, feeSummaryProvider's allFees fold, todayCollection's
-- allFees fold, finance hub's fee fold, and the principal
-- dashboard's pending-fees section (top 3 + count).
CREATE OR REPLACE FUNCTION public.dashboard_fee_totals(
  p_tenant_id UUID,
  p_month TEXT,
  p_month_start DATE,
  p_next_month_start DATE,
  p_today DATE
)
RETURNS JSONB
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public
AS $$
  WITH live_fees AS (
    SELECT f.*,
           CASE
             WHEN f.amount_paid >= f.amount_due THEN 'paid'
             WHEN f.due_date IS NOT NULL AND f.due_date < p_today
               THEN 'past_due'
             WHEN f.amount_paid > 0 THEN 'partial'
             ELSE 'pending'
           END AS status
      FROM public.fees f
     WHERE f.tenant_id = p_tenant_id
       AND f.deleted_at IS NULL
  ),
  fee_agg AS (
    SELECT
      -- Dashboard pending: unpaid balance of pending/past-due/partial.
      COALESCE(SUM(amount_due - amount_paid) FILTER (
        WHERE status IN ('pending', 'past_due', 'partial')), 0)
        AS pending,
      COUNT(*) FILTER (
        WHERE status IN ('pending', 'past_due', 'partial'))
        AS pending_count,
      -- This month's dues (progress-bar target), all statuses.
      COALESCE(SUM(amount_due) FILTER (WHERE month = p_month), 0)
        AS month_target,
      -- Finance-hub outstanding: any row with a remaining balance.
      COALESCE(SUM(amount_due - amount_paid) FILTER (
        WHERE amount_due > amount_paid), 0)
        AS outstanding,
      COUNT(*) FILTER (WHERE amount_due > amount_paid)
        AS outstanding_records,
      COUNT(*) FILTER (
        WHERE status = 'past_due'
           OR (amount_due > amount_paid AND due_date < p_today))
        AS overdue_records,
      -- Fee summary (feeSummaryProvider semantics, unchanged):
      COUNT(DISTINCT student_id) AS summary_students,
      COUNT(*) FILTER (WHERE status = 'paid') AS summary_paid_count,
      COUNT(*) FILTER (WHERE status IN ('pending', 'past_due'))
        AS summary_pending_count,
      COALESCE(SUM(amount_paid), 0) AS summary_total_collected,
      COALESCE(SUM(amount_due - amount_paid) FILTER (
        WHERE status IN ('pending', 'past_due')), 0)
        AS summary_total_due
      FROM live_fees
  ),
  pay_agg AS (
    SELECT
      COALESCE(SUM(amount) FILTER (
        WHERE payment_date >= p_month_start
          AND payment_date < p_next_month_start), 0)
        AS month_collected,
      COALESCE(SUM(amount) FILTER (WHERE payment_date = p_today), 0)
        AS today_collected
      FROM public.payments
     WHERE tenant_id = p_tenant_id
       AND status = 'posted'
       AND deleted_at IS NULL
  ),
  top_pending AS (
    SELECT COALESCE(jsonb_agg(row_to_json(t)), '[]'::jsonb) AS rows
      FROM (
        SELECT COALESCE(s.name, 'طالب علم') AS student_name,
               f.month,
               (f.amount_due - f.amount_paid) AS remaining,
               f.status
          FROM live_fees f
          LEFT JOIN public.students s ON s.id = f.student_id
         WHERE f.status IN ('pending', 'past_due', 'partial')
         ORDER BY (f.amount_due - f.amount_paid) DESC, f.due_date
         LIMIT 3
      ) t
  ),
  recent_paid AS (
    SELECT COALESCE(jsonb_agg(row_to_json(t)), '[]'::jsonb) AS rows
      FROM (
        SELECT COALESCE(s.name, 'طالب علم') AS student_name,
               f.amount_paid,
               f.paid_date,
               f.updated_at
          FROM live_fees f
          LEFT JOIN public.students s ON s.id = f.student_id
         WHERE f.status = 'paid'
         ORDER BY COALESCE(f.paid_date::timestamptz, f.updated_at) DESC
         LIMIT 3
      ) t
  )
  SELECT jsonb_build_object(
    'pending', fa.pending,
    'pending_count', fa.pending_count,
    'month_target', fa.month_target,
    'outstanding', fa.outstanding,
    'outstanding_records', fa.outstanding_records,
    'overdue_records', fa.overdue_records,
    'summary_students', fa.summary_students,
    'summary_paid_count', fa.summary_paid_count,
    'summary_pending_count', fa.summary_pending_count,
    'summary_total_collected', fa.summary_total_collected,
    'summary_total_due', fa.summary_total_due,
    'month_collected', pa.month_collected,
    'today_collected', pa.today_collected,
    'top_pending', tp.rows,
    'recent_paid', rp.rows
  )
    FROM fee_agg fa, pay_agg pa, top_pending tp, recent_paid rp;
$$;

REVOKE ALL ON FUNCTION
  public.dashboard_fee_totals(UUID, TEXT, DATE, DATE, DATE) FROM PUBLIC;
REVOKE ALL ON FUNCTION
  public.dashboard_fee_totals(UUID, TEXT, DATE, DATE, DATE) FROM anon;
GRANT EXECUTE ON FUNCTION
  public.dashboard_fee_totals(UUID, TEXT, DATE, DATE, DATE)
  TO authenticated, service_role;

-- ── 2. Today's attendance, collapsed per student ────────────────
-- Same rule as aggregateTodayAttendance (13c): present/late in ANY
-- timing = present; else absent in any; else leave. The old client
-- read was unbounded and silently truncated past 1,000 marks
-- (1,000 students × timings hits that on a normal day).
CREATE OR REPLACE FUNCTION public.dashboard_attendance_today(
  p_tenant_id UUID,
  p_date DATE
)
RETURNS JSONB
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public
AS $$
  WITH per_student AS (
    SELECT student_id,
           BOOL_OR(status IN ('present', 'late')) AS any_present,
           BOOL_OR(status = 'absent') AS any_absent,
           BOOL_OR(status = 'leave') AS any_leave
      FROM public.attendance
     WHERE tenant_id = p_tenant_id
       AND date = p_date
       AND deleted_at IS NULL
     GROUP BY student_id
  )
  SELECT jsonb_build_object(
    'present', COUNT(*) FILTER (WHERE any_present),
    'absent', COUNT(*) FILTER (WHERE NOT any_present AND any_absent),
    'leave', COUNT(*) FILTER (
      WHERE NOT any_present AND NOT any_absent AND any_leave)
  )
    FROM per_student;
$$;

REVOKE ALL ON FUNCTION
  public.dashboard_attendance_today(UUID, DATE) FROM PUBLIC;
REVOKE ALL ON FUNCTION
  public.dashboard_attendance_today(UUID, DATE) FROM anon;
GRANT EXECUTE ON FUNCTION
  public.dashboard_attendance_today(UUID, DATE)
  TO authenticated, service_role;

-- ── 3. Finance totals (ledger + payments + cash) ────────────────
-- Replaces folding a 200-row ledger slice for income/expense totals
-- (silently wrong past 200 posted rows) and the accountant
-- overview's full finance load. Amounts are NUMERIC rupees; the
-- client converts to integer paisa at its boundary.
-- kind <> 'income' counts as expense — identical to the client's
-- LedgerKind.isIncome fold (transfer included), preserved on purpose.
CREATE OR REPLACE FUNCTION public.finance_totals(
  p_tenant_id UUID,
  p_month_start DATE,
  p_next_month_start DATE,
  p_today DATE
)
RETURNS JSONB
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public
AS $$
  WITH ledger AS (
    SELECT *
      FROM public.transactions
     WHERE tenant_id = p_tenant_id
       AND status = 'posted'
       AND deleted_at IS NULL
  ),
  ledger_agg AS (
    SELECT
      COALESCE(SUM(amount) FILTER (WHERE kind = 'income'), 0)
        AS posted_income,
      COALESCE(SUM(amount) FILTER (WHERE kind <> 'income'), 0)
        AS posted_expense,
      COALESCE(SUM(amount) FILTER (
        WHERE entry_date = p_today AND kind = 'income'), 0)
        AS today_income,
      COALESCE(SUM(amount) FILTER (
        WHERE entry_date = p_today AND kind <> 'income'), 0)
        AS today_expense
      FROM ledger
  ),
  pay_agg AS (
    SELECT COALESCE(SUM(amount), 0) AS month_collected
      FROM public.payments
     WHERE tenant_id = p_tenant_id
       AND status = 'posted'
       AND deleted_at IS NULL
       AND payment_date >= p_month_start
       AND payment_date < p_next_month_start
  ),
  cash AS (
    -- Active cash accounts (name contains نقد/cash — the client's
    -- rule): opening balance ± posted ledger on that account.
    SELECT COALESCE(SUM(
             a.opening_balance + COALESCE(t.signed, 0)), 0)
             AS cash_balance
      FROM public.accounts a
      LEFT JOIN (
        SELECT account_id,
               SUM(CASE WHEN kind = 'income' THEN amount
                        ELSE -amount END) AS signed
          FROM ledger
         WHERE account_id IS NOT NULL
         GROUP BY account_id
      ) t ON t.account_id = a.id
     WHERE a.tenant_id = p_tenant_id
       AND a.is_active
       AND a.deleted_at IS NULL
       AND (a.name ILIKE '%cash%'
            OR a.name LIKE '%نقد%'
            OR COALESCE(a.name_urdu, '') LIKE '%نقد%')
  )
  SELECT jsonb_build_object(
    'posted_income', la.posted_income,
    'posted_expense', la.posted_expense,
    'today_income', la.today_income,
    'today_expense', la.today_expense,
    'month_collected', pa.month_collected,
    'cash_balance', c.cash_balance
  )
    FROM ledger_agg la, pay_agg pa, cash c;
$$;

REVOKE ALL ON FUNCTION
  public.finance_totals(UUID, DATE, DATE, DATE) FROM PUBLIC;
REVOKE ALL ON FUNCTION
  public.finance_totals(UUID, DATE, DATE, DATE) FROM anon;
GRANT EXECUTE ON FUNCTION
  public.finance_totals(UUID, DATE, DATE, DATE)
  TO authenticated, service_role;

-- ── 4. Worst fee status per student (student-list chip) ─────────
-- One row per student who has any live fee row — bounded by the
-- roster, not by fee history. Rank: past_due > partial > pending
-- > paid (the client's _worseStatus, unchanged).
CREATE OR REPLACE FUNCTION public.fee_status_by_student(
  p_tenant_id UUID
)
RETURNS TABLE (student_id UUID, status TEXT)
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public
AS $$
  SELECT DISTINCT ON (d.student_id) d.student_id, d.status
    FROM (
      SELECT f.student_id,
             CASE
               WHEN f.amount_paid >= f.amount_due THEN 'paid'
               WHEN f.due_date IS NOT NULL
                    AND f.due_date < CURRENT_DATE THEN 'past_due'
               WHEN f.amount_paid > 0 THEN 'partial'
               ELSE 'pending'
             END AS status
        FROM public.fees f
       WHERE f.tenant_id = p_tenant_id
         AND f.deleted_at IS NULL
    ) d
   ORDER BY d.student_id,
            CASE d.status
              WHEN 'past_due' THEN 4
              WHEN 'partial' THEN 3
              WHEN 'pending' THEN 2
              ELSE 1
            END DESC;
$$;

REVOKE ALL ON FUNCTION public.fee_status_by_student(UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.fee_status_by_student(UUID) FROM anon;
GRANT EXECUTE ON FUNCTION public.fee_status_by_student(UUID)
  TO authenticated, service_role;


-- ── 4b. Platform (master) dashboard counts ──────────────────────
-- Previously the master dashboard fetched every tenant's student /
-- staff / membership rows to count them client-side (capped at
-- 1,000 — silently wrong). SECURITY INVOKER: platform-admin RLS
-- sees all tenants; anyone else sees only what RLS already let
-- them read, exactly as with the direct selects this replaces.
CREATE OR REPLACE FUNCTION public.platform_counts(
  p_expiring_before TIMESTAMPTZ
)
RETURNS JSONB
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public
AS $$
  SELECT jsonb_build_object(
    'tenants_total', (SELECT COUNT(*) FROM public.tenants),
    'tenants_by_status', COALESCE((
      SELECT jsonb_object_agg(status, n)
        FROM (SELECT status, COUNT(*) AS n
                FROM public.tenants GROUP BY status) s), '{}'::jsonb),
    'students', (SELECT COUNT(*) FROM public.students
                  WHERE deleted_at IS NULL),
    'staff', (SELECT COUNT(*) FROM public.staff
               WHERE deleted_at IS NULL),
    'users', (SELECT COUNT(DISTINCT user_id)
                FROM public.tenant_memberships),
    'subs_active', (SELECT COUNT(*) FROM public.tenant_subscriptions
                     WHERE status = 'active'),
    'subs_expiring', (SELECT COUNT(*) FROM public.tenant_subscriptions
                       WHERE status = 'active'
                         AND expires_at IS NOT NULL
                         AND expires_at < p_expiring_before)
  );
$$;

REVOKE ALL ON FUNCTION public.platform_counts(TIMESTAMPTZ) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.platform_counts(TIMESTAMPTZ) FROM anon;
GRANT EXECUTE ON FUNCTION public.platform_counts(TIMESTAMPTZ)
  TO authenticated, service_role;

-- ── 5. Indexes for the aggregate scans ──────────────────────────
-- (No fees.status column exists live — index the derivation inputs.)
DROP INDEX IF EXISTS public.idx_082_fees_tenant_status;
CREATE INDEX IF NOT EXISTS idx_082_fees_tenant_due_date
  ON public.fees (tenant_id, due_date) WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_082_fees_tenant_month
  ON public.fees (tenant_id, month) WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_082_payments_tenant_status_date
  ON public.payments (tenant_id, status, payment_date)
  WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_082_transactions_tenant_status_kind
  ON public.transactions (tenant_id, status, kind)
  WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_082_attendance_tenant_date
  ON public.attendance (tenant_id, date) WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_082_students_tenant_active
  ON public.students (tenant_id, is_active) WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_082_staff_tenant_active
  ON public.staff (tenant_id, is_active) WHERE deleted_at IS NULL;

INSERT INTO public.schema_migrations(version)
VALUES ('082_perf_aggregates')
ON CONFLICT DO NOTHING;

COMMIT;
