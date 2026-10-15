-- ═══════════════════════════════════════════════════════════════════
-- 049_tenant_isolation_fixes.sql — suspension enforcement + oracle lockdown
--
-- Closes the gaps found in the 2026-10-15 commercial-readiness inspection:
--
-- (1) Suspension was half-enforced. is_tenant_member() (038) requires the
--     tenant to be active, but user_is_tenant_admin(), is_tenant_admin(),
--     tenant_has_permission() and is_tenant_owner() checked only
--     tm.is_active. Every RLS policy keyed on those helpers alone
--     (tenant_settings, tenant_modules, role/permission/delegation tables,
--     user_accounts, student_guardians, teacher_class_assignments,
--     devices, licenses) stayed WRITABLE in a suspended tenant.
--     Fix: a tenant_is_active() helper ANDed into each helper's
--     membership branch (single point — is_tenant_admin() delegates to
--     user_is_tenant_admin(), so it is fixed transitively). The
--     is_platform_admin() short-circuit is preserved: platform admins
--     must be able to manage suspended tenants (e.g. to unsuspend).
--
-- (2) check_tenant_access(uuid) (038, RETURNS jsonb) is granted to
--     `authenticated` and had NO membership check: any JWT holder could
--     pass an arbitrary tenant UUID and read suspension_reason,
--     admin_message and expires_at — a cross-tenant billing-notes oracle.
--     Fix: non-members (and non-platform-admins) now get
--     {allowed:false, reason:'forbidden'} with NULL details. Members of
--     the tenant (even when suspended) still see their own details so
--     the app can render the "suspended" screen.
--
-- (3) Residual oracles left granted by 031: user_is_tenant_admin(UUID,UUID),
--     scope_allows(UUID,UUID,TEXT,UUID), result_class_id(UUID,UUID).
--     Verified 2026-10-15: no live RPC callers in lib/ or
--     supabase/functions/ (Dart references are comments only — the app
--     keeps a client-side mirror). RLS policies invoke these as
--     SECURITY DEFINER, so revoking the direct-execute grant does not
--     affect policy evaluation. Fix: REVOKE from authenticated/anon,
--     GRANT to service_role (edge functions).
--
-- (4) demo_install()'s comment claimed "not suspended" but only checked
--     existence; demo_remove() checked nothing. Fix: enforce_tenant_active()
--     helper called at the top of both (fail-closed).
--
-- (5) tenant_set_status() RPC: manage-tenant's suspend/reactivate/archive
--     previously did UPDATE then a separate audit INSERT — an audit failure
--     returned 200 with a warning, leaving a status flip with no audit
--     trail. The RPC performs both in ONE transaction: any failure rolls
--     back the status change. Callable by service_role only (the edge
--     function authorizes platform-admin first).
--
-- Idempotent: CREATE OR REPLACE / REVOKE (no-op when absent).
-- ═══════════════════════════════════════════════════════════════════


-- ── (A) tenant_is_active + enforce_tenant_active helpers ────────────
-- Mirrors the status predicate already used by is_tenant_member() (038):
-- status NOT IN ('suspended','expired','cancelled') AND not past expires_at.
-- Internal helper: NOT granted to authenticated (policies/edge use it as
-- definer / via service_role).

CREATE OR REPLACE FUNCTION public.tenant_is_active(p_tenant_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE((
    SELECT t.status NOT IN ('suspended', 'expired', 'cancelled')
       AND (t.expires_at IS NULL OR t.expires_at > now())
      FROM public.tenants t
     WHERE t.id = p_tenant_id
  ), false);
$$;

REVOKE ALL ON FUNCTION public.tenant_is_active(UUID) FROM PUBLIC, anon, authenticated;

COMMENT ON FUNCTION public.tenant_is_active(UUID) IS
  '049: internal — true when the tenant exists, is not suspended/expired/cancelled, and not past expires_at.';


CREATE OR REPLACE FUNCTION public.enforce_tenant_active(p_tenant_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public.tenant_is_active(p_tenant_id) THEN
    RAISE EXCEPTION 'tenant % is not active (suspended/expired/cancelled)', p_tenant_id
      USING ERRCODE = 'P0001';
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.enforce_tenant_active(UUID) FROM PUBLIC, anon, authenticated;

COMMENT ON FUNCTION public.enforce_tenant_active(UUID) IS
  '049: raises when the tenant is not active; call at the top of any RPC that must not run for suspended tenants.';


-- ── (B1) user_is_tenant_admin: membership branch now requires active tenant ──
-- is_tenant_admin() (020) delegates to this helper, so it is fixed transitively.

CREATE OR REPLACE FUNCTION public.user_is_tenant_admin(p_tenant_id UUID, p_user_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
           SELECT 1 FROM public.platform_admins pa
            WHERE pa.user_id = p_user_id
         )
      OR (
           public.tenant_is_active(p_tenant_id)
           AND EXISTS (
             SELECT 1 FROM public.tenant_memberships tm
              WHERE tm.tenant_id = p_tenant_id
                AND tm.user_id   = p_user_id
                AND tm.is_active
                AND tm.role IN ('tenant_owner', 'tenant_admin')
           )
         );
$$;


-- ── (B2) tenant_has_permission: non-platform branches require active tenant ──

CREATE OR REPLACE FUNCTION public.tenant_has_permission(p_tenant_id UUID, p_code TEXT)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT public.is_platform_admin()
      OR (
           public.tenant_is_active(p_tenant_id)
           AND (
             public.user_effective_permission(p_tenant_id, auth.uid(), p_code)
             OR (
                  NOT public.user_code_denied(p_tenant_id, auth.uid(), p_code)
                  AND EXISTS (
                        SELECT 1
                          FROM public.permission_delegations d
                          JOIN public.permissions p ON p.id = d.permission_id
                         WHERE d.tenant_id    = p_tenant_id
                           AND d.delegatee_id = auth.uid()
                           AND p.code         = p_code
                           AND (d.starts_at  IS NULL OR d.starts_at  <= now())
                           AND (d.expires_at IS NULL OR d.expires_at >  now())
                      )
                )
           )
         );
$$;


-- ── (B3) is_tenant_owner: membership branch now requires active tenant ──

CREATE OR REPLACE FUNCTION public.is_tenant_owner(p_tenant_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT public.is_platform_admin()
      OR (
           public.tenant_is_active(p_tenant_id)
           AND EXISTS (
             SELECT 1 FROM public.tenant_memberships tm
             WHERE tm.tenant_id = p_tenant_id
               AND tm.user_id   = auth.uid()
               AND tm.is_active
               AND tm.role = 'tenant_owner'
           )
         );
$$;


-- ── (C) check_tenant_access: membership gate before returning details ──
-- Keeps the 038 jsonb contract ({allowed, reason, suspension_reason,
-- admin_message, expires_at}). Non-members get 'forbidden' with NULL
-- details; members (even of a suspended tenant) see their own details.

CREATE OR REPLACE FUNCTION public.check_tenant_access(p_tenant_id UUID)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
  v_suspended   BOOLEAN;
  v_expires_at  TIMESTAMPTZ;
  v_susp_reason TEXT;
  v_message     TEXT;
  v_found       BOOLEAN;
BEGIN
  -- 049: cross-tenant oracle closed — membership (or platform admin)
  -- is required before ANY tenant details are disclosed.
  -- service_role bypasses (edge functions / admin tooling).
  IF NOT public.is_platform_admin()
     AND COALESCE(auth.role(), '') <> 'service_role'
     AND NOT EXISTS (
       SELECT 1 FROM public.tenant_memberships tm
        WHERE tm.tenant_id = p_tenant_id
          AND tm.user_id   = auth.uid()
          AND tm.is_active
     ) THEN
    RETURN jsonb_build_object(
      'allowed', FALSE,
      'reason', 'forbidden',
      'suspension_reason', NULL::TEXT,
      'admin_message', NULL::TEXT,
      'expires_at', NULL::TIMESTAMPTZ
    );
  END IF;

  SELECT TRUE, t.is_suspended, t.expires_at, t.suspension_reason, t.admin_message
    INTO v_found, v_suspended, v_expires_at, v_susp_reason, v_message
    FROM public.tenants t
   WHERE t.id = p_tenant_id;

  IF NOT COALESCE(v_found, FALSE) THEN
    RETURN jsonb_build_object(
      'allowed', FALSE,
      'reason', 'not_found',
      'suspension_reason', NULL::TEXT,
      'admin_message', NULL::TEXT,
      'expires_at', NULL::TIMESTAMPTZ
    );
  END IF;

  IF COALESCE(v_suspended, FALSE) THEN
    RETURN jsonb_build_object(
      'allowed', FALSE,
      'reason', 'suspended',
      'suspension_reason', v_susp_reason,
      'admin_message', v_message,
      'expires_at', v_expires_at
    );
  END IF;

  IF v_expires_at IS NOT NULL AND v_expires_at <= now() THEN
    RETURN jsonb_build_object(
      'allowed', FALSE,
      'reason', 'expired',
      'suspension_reason', NULL::TEXT,
      'admin_message', v_message,
      'expires_at', v_expires_at
    );
  END IF;

  RETURN jsonb_build_object(
    'allowed', TRUE,
    'reason', 'ok',
    'suspension_reason', NULL::TEXT,
    'admin_message', v_message,
    'expires_at', v_expires_at
  );
END;
$function$;

-- Grant stays for authenticated (the app calls it); the membership gate
-- inside is now the enforcement.
GRANT EXECUTE ON FUNCTION public.check_tenant_access(UUID) TO authenticated;


-- ── (D) Revoke residual parameterized oracles (031 follow-up) ──────
-- Verified 2026-10-15: no live callers in lib/ or supabase/functions/.
-- RLS policies keep working (SECURITY DEFINER); edge functions use
-- service_role which bypasses grants.

REVOKE EXECUTE ON FUNCTION public.user_is_tenant_admin(UUID, UUID) FROM authenticated, anon;
REVOKE EXECUTE ON FUNCTION public.scope_allows(UUID, UUID, TEXT, UUID) FROM authenticated, anon;
REVOKE EXECUTE ON FUNCTION public.result_class_id(UUID, UUID) FROM authenticated, anon;

GRANT EXECUTE ON FUNCTION public.user_is_tenant_admin(UUID, UUID) TO service_role;
GRANT EXECUTE ON FUNCTION public.scope_allows(UUID, UUID, TEXT, UUID) TO service_role;
GRANT EXECUTE ON FUNCTION public.result_class_id(UUID, UUID) TO service_role;


-- ── (E) tenant_set_status: atomic status flip + audit ──────────────
-- manage-tenant previously ran UPDATE then a separate audit INSERT; an
-- audit failure left a status change with no trail (200 + warning).
-- This RPC does both in ONE transaction — any failure rolls everything
-- back. Authorization lives in the edge function (requirePlatformAdmin);
-- the RPC itself is service_role-only.

CREATE OR REPLACE FUNCTION public.tenant_set_status(
  p_tenant_id UUID,
  p_status    TEXT,
  p_reason    TEXT,
  p_actor_id  UUID
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_prev TEXT;
BEGIN
  IF p_status NOT IN ('trial', 'active', 'suspended', 'expired', 'cancelled', 'archived') THEN
    RAISE EXCEPTION 'tenant_set_status: invalid status %', p_status;
  END IF;

  SELECT t.status INTO v_prev FROM public.tenants t WHERE t.id = p_tenant_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'tenant_set_status: tenant not found';
  END IF;

  IF v_prev = p_status THEN
    RETURN jsonb_build_object(
      'tenant_id', p_tenant_id, 'prev_status', v_prev,
      'status', p_status, 'changed', false);
  END IF;

  UPDATE public.tenants SET status = p_status WHERE id = p_tenant_id;

  -- Same transaction: if this INSERT fails, the UPDATE rolls back.
  INSERT INTO public.audit_logs
    (tenant_id, user_id, action, entity, entity_id, old_data, new_data)
  VALUES
    (p_tenant_id, p_actor_id, 'tenant.status.' || p_status, 'tenants', p_tenant_id,
     jsonb_build_object('status', v_prev),
     jsonb_build_object('status', p_status, 'reason', p_reason));

  RETURN jsonb_build_object(
    'tenant_id', p_tenant_id, 'prev_status', v_prev,
    'status', p_status, 'changed', true);
END;
$$;

REVOKE ALL ON FUNCTION public.tenant_set_status(UUID, TEXT, TEXT, UUID)
  FROM PUBLIC, anon, authenticated;

COMMENT ON FUNCTION public.tenant_set_status(UUID, TEXT, TEXT, UUID) IS
  '049: atomic tenant status flip + audit insert; service_role only (manage-tenant edge function).';

-- ── (F) demo_install / demo_remove: block suspended tenants ─────────
-- 047 claimed "not suspended" but only checked existence (install) or
-- nothing (remove). Both now fail closed via enforce_tenant_active().
-- Bodies below are byte-identical to 047 except the PERFORM line.

CREATE OR REPLACE FUNCTION public.demo_install(p_tenant_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_existing bigint;
  d1 uuid := gen_random_uuid(); d2 uuid := gen_random_uuid(); d3 uuid := gen_random_uuid();
  c1 uuid := gen_random_uuid(); c2 uuid := gen_random_uuid();
  c3 uuid := gen_random_uuid(); c4 uuid := gen_random_uuid();
  fs1 uuid := gen_random_uuid();
  fi1 uuid := gen_random_uuid(); fi2 uuid := gen_random_uuid(); fi3 uuid := gen_random_uuid();
  a_cash uuid := gen_random_uuid(); a_bank uuid := gen_random_uuid();
  s uuid;
  i int;
  student_ids uuid[] := '{}';
  v_names text[] := ARRAY['محمد احمد','علی رضا','حسن جاوید','عمر فاروق','بلال احمد','زید اکرم',
    'حمزہ شاہد','طلحہ محمود','عبداللہ نعیم','ابوبکر صدیق','عثمان غنی','سلمان راشد'];
  v_fathers text[] := ARRAY['محمد اسلم','عبدالرحیم','محمد شریف','غلام محمد','اللہ دتہ','محمد یوسف',
    'عبدالکریم','حاجی محمد دین','محمد اکرم','چوہدری انور علی','محمد صادق','عبدالغفار'];
  v_classes uuid[];
  v_darjas uuid[];
BEGIN

  -- 049: fail-closed — no demo operations for suspended/expired/cancelled tenants.
  PERFORM public.enforce_tenant_active(p_tenant_id);
  -- Idempotency: never install twice.
  SELECT count(*) INTO v_existing FROM public.students
   WHERE tenant_id = p_tenant_id AND is_demo = true;
  IF v_existing > 0 THEN
    RETURN jsonb_build_object('already_installed', true);
  END IF;

  -- Tenant must exist and not be suspended.
  IF NOT EXISTS (SELECT 1 FROM public.tenants WHERE id = p_tenant_id) THEN
    RAISE EXCEPTION 'demo_install: tenant not found';
  END IF;

  -- ── Darjas ──
  INSERT INTO public.darjas (id, tenant_id, name, name_urdu, name_en, order_num, is_active, is_demo)
  VALUES
    (d1, p_tenant_id, 'ناظرہ قرآن', 'ناظرہ قرآن', 'Nazra Quran', 1, true, true),
    (d2, p_tenant_id, 'حفظ قرآن', 'حفظ قرآن', 'Hifz-e-Quran', 2, true, true),
    (d3, p_tenant_id, 'درجہ اول', 'درجہ اول', 'Grade 1', 3, true, true);
  v_darjas := ARRAY[d1, d2, d3];

  -- ── Classes ──
  INSERT INTO public.classes (id, tenant_id, darja_id, name, capacity, is_active, is_demo)
  VALUES
    (c1, p_tenant_id, d1, 'ناظرہ (الف)', 30, true, true),
    (c2, p_tenant_id, d1, 'ناظرہ (ب)', 30, true, true),
    (c3, p_tenant_id, d2, 'حفظ (الف)', 25, true, true),
    (c4, p_tenant_id, d3, 'درجہ اول (الف)', 35, true, true);
  v_classes := ARRAY[c1, c2, c3, c4];

  -- ── Students (12) ──
  FOR i IN 1..12 LOOP
    s := gen_random_uuid();
    student_ids := student_ids || s;
    INSERT INTO public.students
      (id, tenant_id, roll_no, name, father_name, darja_id, class_id,
       phone, address, date_of_admit, is_active, is_demo)
    VALUES
      (s, p_tenant_id, 'DEMO-2026-' || lpad(i::text, 3, '0'),
       v_names[i], v_fathers[i], v_darjas[((i-1) % 3) + 1], v_classes[((i-1) % 4) + 1],
       '0301-2000' || lpad(i::text, 3, '0'), 'لاہور', CURRENT_DATE - 90, true, true);
  END LOOP;

  -- ── Staff (4) ──
  INSERT INTO public.staff
    (id, tenant_id, name, father_name, designation, department, phone, salary, joining_date, is_active, is_demo)
  VALUES
    (gen_random_uuid(), p_tenant_id, 'قاری محمد یوسف', 'حاجی عبداللہ', 'استاد', 'ناظرہ', '0301-3000001', 35000, CURRENT_DATE - 400, true, true),
    (gen_random_uuid(), p_tenant_id, 'مولانا عبدالرحمن', 'مفتی محمد شفیع', 'استاد', 'حفظ', '0301-3000002', 40000, CURRENT_DATE - 500, true, true),
    (gen_random_uuid(), p_tenant_id, 'محمد عمران', 'محمد صدیق', 'محاسب', 'انتظامیہ', '0301-3000003', 45000, CURRENT_DATE - 300, true, true),
    (gen_random_uuid(), p_tenant_id, 'حافظ محمد طاہر', 'محمد رفیق', 'مہتمم', 'انتظامیہ', '0301-3000004', 60000, CURRENT_DATE - 700, true, true);

  -- ── Fee structure + items ──
  INSERT INTO public.fee_structures (id, tenant_id, name, name_urdu, academic_year, is_active, is_demo)
  VALUES (fs1, p_tenant_id, 'ماہانہ فیس 2026', 'ماہانہ فیس 2026', '2026-27', true, true);
  INSERT INTO public.fee_items (id, tenant_id, fee_structure_id, name, name_urdu, amount, frequency, is_active, is_demo)
  VALUES
    (fi1, p_tenant_id, fs1, 'ٹیوشن فیس', 'ٹیوشن فیس', 500, 'monthly', true, true),
    (fi2, p_tenant_id, fs1, 'داخلہ فیس', 'داخلہ فیس', 1000, 'one_time', true, true),
    (fi3, p_tenant_id, fs1, 'امتحانی فیس', 'امتحانی فیس', 300, 'quarterly', true, true);

  -- ── Accounts ──
  INSERT INTO public.accounts (id, tenant_id, code, name, name_urdu, account_type, opening_balance, is_active, is_demo)
  VALUES
    (a_cash, p_tenant_id, 'CASH-01', 'نقد', 'نقد', 'asset', 50000, true, true),
    (a_bank, p_tenant_id, 'BANK-01', 'بینک اکاؤنٹ', 'بینک اکاؤنٹ', 'asset', 200000, true, true);

  -- ── Invoices + items + payments (6 invoices, 4 paid) ──
  FOR i IN 1..6 LOOP
    DECLARE
      inv uuid := gen_random_uuid();
      itm uuid := gen_random_uuid();
    BEGIN
      INSERT INTO public.invoices
        (id, invoice_number, tenant_id, student_id, fee_structure_id,
         billing_month, issue_date, due_date, subtotal, status, is_demo)
      VALUES
        (inv, 'INV-DEMO-' || lpad(i::text, 3, '0'), p_tenant_id, student_ids[i], fs1,
         to_char(CURRENT_DATE, 'YYYY-MM'), CURRENT_DATE - 5, CURRENT_DATE + 10,
         500, 'issued', true);
      INSERT INTO public.invoice_items
        (id, tenant_id, invoice_id, fee_item_id, description, quantity, unit_amount, is_demo)
      VALUES
        (itm, p_tenant_id, inv, fi1, 'ٹیوشن فیس', 1, 500, true);
      IF i <= 4 THEN
        INSERT INTO public.payments
          (id, tenant_id, student_id, invoice_id, account_id, amount,
           payment_date, method, receipt_number, status, is_demo)
        VALUES
          (gen_random_uuid(), p_tenant_id, student_ids[i], inv, a_cash, 500,
           CURRENT_DATE - 2, 'cash', 'R-DEMO-' || lpad(i::text, 3, '0'), 'draft', true);
      END IF;
    END;
  END LOOP;

  -- ── Income / expenses ──
  INSERT INTO public.income (id, tenant_id, source_type, donor_name, amount, account_id, received_date, receipt_number, description, status, is_demo)
  VALUES
    (gen_random_uuid(), p_tenant_id, 'donation', 'الحاج محمد بشیر', 25000, a_cash, CURRENT_DATE - 10, 'IN-DEMO-001', 'عطیہ برائے مدرسہ', 'draft', true),
    (gen_random_uuid(), p_tenant_id, 'donation', 'محمد فاروق', 15000, a_bank, CURRENT_DATE - 3, 'IN-DEMO-002', 'ماہانہ چندہ', 'draft', true);
  INSERT INTO public.expenses (id, tenant_id, category, recipient, amount, account_id, expense_date, description, status, is_demo)
  VALUES
    (gen_random_uuid(), p_tenant_id, 'utilities', 'لیسکو', 8500, a_cash, CURRENT_DATE - 7, 'بجلی کا بل', 'draft', true),
    (gen_random_uuid(), p_tenant_id, 'maintenance', 'مستری محمد خان', 12000, a_cash, CURRENT_DATE - 4, 'مرمت کا کام', 'draft', true);

  -- Post the finance rows (draft → posted), like real usage.
  UPDATE public.payments SET status = 'posted'
   WHERE tenant_id = p_tenant_id AND is_demo = true AND status = 'draft';
  UPDATE public.income SET status = 'posted'
   WHERE tenant_id = p_tenant_id AND is_demo = true AND status = 'draft';
  UPDATE public.expenses SET status = 'posted'
   WHERE tenant_id = p_tenant_id AND is_demo = true AND status = 'draft';

  -- ── Announcements + exam ──
  INSERT INTO public.announcements (id, tenant_id, title, body, target_role, is_active, is_demo)
  VALUES
    (gen_random_uuid(), p_tenant_id, 'داخلے جاری ہیں', 'نئے تعلیمی سال کے داخلے جاری ہیں۔ خواہشمند حضرات دفتر سے رابطہ کریں۔', 'all', true, true),
    (gen_random_uuid(), p_tenant_id, 'ماہانہ امتحان', 'اگلے ہفتے ماہانہ امتحان ہوگا۔ تمام طلبہ تیاری کریں۔', 'all', true, true);
  INSERT INTO public.exams (id, tenant_id, name, class_id, exam_date, total_marks, is_demo)
  VALUES
    (gen_random_uuid(), p_tenant_id, 'ماہانہ امتحان — ناظرہ', c1, CURRENT_DATE + 7, 100, true);

  -- Flag auto-created ledger transactions that stem from demo rows.
  -- The immutability guard blocks UPDATE on posted transactions; demo
  -- install is the one legitimate exception — disable inside this
  -- transaction, re-enable before return (rollback restores on failure).
  ALTER TABLE public.transactions DISABLE TRIGGER trg_transactions_guard_immutable;
  UPDATE public.transactions t SET is_demo = true
   WHERE t.tenant_id = p_tenant_id AND t.is_demo = false AND (
     EXISTS (SELECT 1 FROM public.payments p
              WHERE p.id = t.reference_id AND p.tenant_id = p_tenant_id AND p.is_demo = true)
     OR EXISTS (SELECT 1 FROM public.income i
              WHERE i.id = t.reference_id AND i.tenant_id = p_tenant_id AND i.is_demo = true)
     OR EXISTS (SELECT 1 FROM public.expenses e
              WHERE e.id = t.reference_id AND e.tenant_id = p_tenant_id AND e.is_demo = true)
   );
  ALTER TABLE public.transactions ENABLE TRIGGER trg_transactions_guard_immutable;

  RETURN jsonb_build_object(
    'installed', true,
    'counts', public.demo_status(p_tenant_id)
  );
END $$;

CREATE OR REPLACE FUNCTION public.demo_remove(p_tenant_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_count bigint := 0;
  c bigint;
BEGIN

  -- 049: fail-closed — no demo operations for suspended/expired/cancelled tenants.
  PERFORM public.enforce_tenant_active(p_tenant_id);
  -- Count before delete (for the response).
  SELECT count(*) INTO v_count FROM public.students
   WHERE tenant_id = p_tenant_id AND is_demo = true;

  -- Finance immutability guards block DELETE of posted rows.
  -- Demo cleanup is the one legitimate exception: disable inside this
  -- transaction; rollback restores them on any failure.
  ALTER TABLE public.invoices            DISABLE TRIGGER trg_invoices_guard_immutable;
  ALTER TABLE public.payments            DISABLE TRIGGER trg_payments_guard_immutable;
  ALTER TABLE public.income              DISABLE TRIGGER trg_income_guard_immutable;
  ALTER TABLE public.expenses            DISABLE TRIGGER trg_expenses_guard_immutable;
  ALTER TABLE public.discounts           DISABLE TRIGGER trg_discounts_guard_immutable;
  ALTER TABLE public.payment_allocations DISABLE TRIGGER trg_payment_allocations_guard_immutable;
  ALTER TABLE public.transactions        DISABLE TRIGGER trg_transactions_guard_immutable;
  ALTER TABLE public.invoice_items       DISABLE TRIGGER trg_invoice_items_parent_guard;
  ALTER TABLE public.invoice_items       DISABLE TRIGGER trg_invoice_items_recalc;

  -- Children before parents (FK-safe order). EVERY delete is scoped to
  -- (tenant_id, is_demo=true) — real rows can never match.
  --
  -- Transactions FIRST: they reference accounts via FK, and pre-fix installs
  -- left 8 posted transactions with is_demo=false. The robust predicate
  -- catches both flagged rows and unflagged rows whose reference_id points
  -- to a demo payment/income/expense. The immutability guard is already
  -- disabled above.
  DELETE FROM public.transactions t
   WHERE t.tenant_id = p_tenant_id AND (
     t.is_demo = true
     OR EXISTS (SELECT 1 FROM public.payments p
                 WHERE p.id = t.reference_id AND p.tenant_id = p_tenant_id AND p.is_demo = true)
     OR EXISTS (SELECT 1 FROM public.income i
                 WHERE i.id = t.reference_id AND i.tenant_id = p_tenant_id AND i.is_demo = true)
     OR EXISTS (SELECT 1 FROM public.expenses e
                 WHERE e.id = t.reference_id AND e.tenant_id = p_tenant_id AND e.is_demo = true)
   );
  DELETE FROM public.notifications       WHERE tenant_id = p_tenant_id AND is_demo = true;
  DELETE FROM public.scholarships        WHERE tenant_id = p_tenant_id AND is_demo = true;
  DELETE FROM public.payments            WHERE tenant_id = p_tenant_id AND is_demo = true;
  DELETE FROM public.invoice_items       WHERE tenant_id = p_tenant_id AND is_demo = true;
  DELETE FROM public.discounts           WHERE tenant_id = p_tenant_id AND is_demo = true;
  DELETE FROM public.invoices            WHERE tenant_id = p_tenant_id AND is_demo = true;
  DELETE FROM public.income              WHERE tenant_id = p_tenant_id AND is_demo = true;
  DELETE FROM public.expenses            WHERE tenant_id = p_tenant_id AND is_demo = true;
  DELETE FROM public.accounts            WHERE tenant_id = p_tenant_id AND is_demo = true;
  DELETE FROM public.fee_items           WHERE tenant_id = p_tenant_id AND is_demo = true;
  DELETE FROM public.fee_structures      WHERE tenant_id = p_tenant_id AND is_demo = true;
  DELETE FROM public.exams               WHERE tenant_id = p_tenant_id AND is_demo = true;
  DELETE FROM public.announcements       WHERE tenant_id = p_tenant_id AND is_demo = true;
  DELETE FROM public.students            WHERE tenant_id = p_tenant_id AND is_demo = true;
  DELETE FROM public.classes             WHERE tenant_id = p_tenant_id AND is_demo = true;
  DELETE FROM public.darjas              WHERE tenant_id = p_tenant_id AND is_demo = true;
  DELETE FROM public.staff               WHERE tenant_id = p_tenant_id AND is_demo = true;

  -- Re-enable guards before commit.
  ALTER TABLE public.invoices            ENABLE TRIGGER trg_invoices_guard_immutable;
  ALTER TABLE public.payments            ENABLE TRIGGER trg_payments_guard_immutable;
  ALTER TABLE public.income              ENABLE TRIGGER trg_income_guard_immutable;
  ALTER TABLE public.expenses            ENABLE TRIGGER trg_expenses_guard_immutable;
  ALTER TABLE public.discounts           ENABLE TRIGGER trg_discounts_guard_immutable;
  ALTER TABLE public.payment_allocations ENABLE TRIGGER trg_payment_allocations_guard_immutable;
  ALTER TABLE public.transactions        ENABLE TRIGGER trg_transactions_guard_immutable;
  ALTER TABLE public.invoice_items       ENABLE TRIGGER trg_invoice_items_parent_guard;
  ALTER TABLE public.invoice_items       ENABLE TRIGGER trg_invoice_items_recalc;

  RETURN jsonb_build_object('removed', true, 'demo_students_removed', v_count);
END $$;

-- Lock down: only service_role may call these (the Edge Function).

-- Keep the service-role-only lockdown from 047 (defense in depth;
-- re-asserted here so 049 is self-contained).
REVOKE ALL ON FUNCTION public.demo_install(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.demo_remove(uuid)  FROM PUBLIC, anon, authenticated;

-- New helpers are internal-only (already revoked above, re-asserted).
REVOKE ALL ON FUNCTION public.tenant_set_status(UUID, TEXT, TEXT, UUID)
  FROM PUBLIC, anon, authenticated;


-- ── ledger ───────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version) VALUES ('049_tenant_isolation_fixes')
ON CONFLICT DO NOTHING;
