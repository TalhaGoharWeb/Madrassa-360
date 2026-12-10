-- ═══════════════════════════════════════════════════════════════════
-- 08_fee_payment_hardening.sql — REG-P0-001 / REG-P1-010 (048/053/054)
--
-- DB-level verification for the hardened fee-collection money path.
-- Run against STAGING after migrations 048 + 053 + 054 are applied:
--   psql "<staging-direct-url>" -v ON_ERROR_STOP=1 -f test/db/08_fee_payment_hardening.sql
--      (postgres superuser / service_role connection string; fixtures
--      write to auth.users and bypass RLS for setup.)
-- Wrapped in a transaction, rolled back at the end — leaves no rows.
--
-- Verifies fee_apply_payment as it stands after 054 (dedupe scope is
-- (tenant_id, idempotency_key, fee_id); the same key on a DIFFERENT fee
-- raises — REG-P3-022; p_collected_by validated — REG-P3-026):
--   (1) convergence: two applies with distinct keys add up exactly
--       (atomic increment, no lost update). (1a) runs sequentially
--       in-script; the TRUE concurrent two-session check (1b) cannot
--       run inside one psql session — see MANUAL note at the end.
--   (2) retry with same idempotency key → single payment
--       (duplicate=true, same payment_id/receipt, one row, balance
--       unmoved).
--   (3) overpayment rejected; balance unchanged.
--   (4) receipt numbers unique + sequential per tenant
--       (FEE-YYYY-NNNNNN, numeric suffix +1 per mint).
--   (5) cross-tenant idempotency-key isolation: the same key in
--       tenant B mints its own payment (no collision with tenant A).
--   (6) trigger path (offline/sync drain): a queued payment inserted
--       as 'draft' with fee_id gets its receipt minted + the atomic
--       increment from trg_payments_fee_apply, then draft→posted
--       fires trg_payments_post and writes the canonical ledger row.
--       034's trg_payments_force_draft REJECTS a direct 'posted'
--       insert, so (6) MUST use the draft-then-post flow (053) — the
--       original commented-out block (6) inserted 'posted' and could
--       never pass. (6c) pins that rejection as a negative control.
--
-- Uses fixed UUIDs in the 0aaa…–0fff… range (never collides with real
-- data). If 048/053/054 are not deployed the script SKIP-notices and
-- exits 0 — it never FAILs a pre-fix snapshot.
--
-- MANUAL (1b) — true concurrency (staging only, two psql sessions):
--   Re-seed the fixtures first (this script rolls its own back): run
--   the fixture INSERTs from the DO block below as superuser, or point
--   the calls at any live fee row with a known balance. Then, at the
--   same moment, in EACH session (as the collector — set the JWT
--   claims to sub 0e0e0e0e-e0e0-4e0e-8e0e-e0e0e0e0e0e0, role
--   authenticated):
--     SELECT public.fee_apply_payment('<tenant>', '<fee>', 10000,
--       'conc-1', NULL, false);   -- session 1
--     SELECT public.fee_apply_payment('<tenant>', '<fee>', 10000,
--       'conc-2', NULL, false);   -- session 2
--   Then verify: amount_paid rose by exactly 200.00 total, two
--   distinct payment rows exist, and the two receipts differ. Both
--   calls must succeed — the row lock (SELECT … FOR UPDATE) serialises
--   them; a lost update shows up as +100.00 instead of +200.00.
-- ═══════════════════════════════════════════════════════════════════

BEGIN;

DO $$
DECLARE
  v_collector UUID := '0e0e0e0e-e0e0-4e0e-8e0e-e0e0e0e0e0e0';
  v_tenant_a  UUID := '0aaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  v_tenant_b  UUID := '0bbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
  v_student_a UUID := '0ccccccc-cccc-4ccc-8ccc-cccccccccccc';
  v_student_b UUID := '0fffffff-ffff-4fff-8fff-ffffffffffff';
  v_fee_a     UUID := '0ddddddd-dddd-4ddd-8ddd-dddddddddddd';
  v_fee_b     UUID := '0eeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
  v_key_c1    TEXT := 'c1111111-1111-4111-8111-111111111111';
  v_key_c2    TEXT := 'c2222222-2222-4222-8222-222222222222';
  v_key1      TEXT := '11111111-1111-4111-8111-111111111111';
  v_key2      TEXT := '22222222-2222-4222-8222-222222222222';
  v_key3      TEXT := '33333333-3333-4333-8333-333333333333';
  v_key_probe TEXT := '99999999-9999-4999-8999-999999999999';
  v_r1        JSONB;
  v_r2        JSONB;
  v_count     INT;
  v_rn1       TEXT;
  v_rn2       TEXT;
  v_paid      NUMERIC(14,2);
  v_due       NUMERIC(14,2);
  v_expected  NUMERIC(14,2) := 0;
  v_pay6      UUID;
  v_rn6       TEXT;
  v_ledger    INT;
  v_deployed  BOOLEAN;
BEGIN
  -- ── presence gate: 048 (RPC + fee trigger) + 053/054 (draft-then-
  --    post RPC body) + 034 (force-draft + posting trigger) ──
  SELECT (
    to_regprocedure('public.fee_apply_payment(UUID,UUID,BIGINT,TEXT,UUID,BOOLEAN)') IS NOT NULL
    AND EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'trg_payments_fee_apply')
    AND EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'trg_payments_force_draft')
    AND EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'trg_payments_post')
    AND EXISTS (SELECT 1 FROM public.permissions WHERE code = 'fees.collect')
  ) INTO v_deployed;
  IF NOT v_deployed THEN
    RAISE NOTICE 'SKIP: 048/053/054 fee hardening not fully deployed (fee_apply_payment / trg_payments_fee_apply / trg_payments_force_draft / trg_payments_post / fees.collect) — REG-P0-001 fix pending';
    RETURN;
  END IF;

  -- ── fixtures (superuser; RLS bypassed) ──
  BEGIN
    INSERT INTO auth.users (id, aud, role, email, encrypted_password,
                           email_confirmed_at, created_at, updated_at,
                           raw_app_meta_data, raw_user_meta_data, is_super_admin)
    VALUES (v_collector, 'authenticated', 'authenticated',
            'fee-collector@example.com', 'dummy', now(), now(), now(), '{}', '{}', false)
    ON CONFLICT (id) DO NOTHING;

    INSERT INTO public.tenants (id, name, slug, status) VALUES
      (v_tenant_a, 'Fee Test Tenant A', 'fee-test-a', 'active'),
      (v_tenant_b, 'Fee Test Tenant B', 'fee-test-b', 'active')
    ON CONFLICT (id) DO UPDATE SET status = 'active';

    INSERT INTO public.tenant_memberships (tenant_id, user_id, role, is_active) VALUES
      (v_tenant_a, v_collector, 'accountant', true),
      (v_tenant_b, v_collector, 'accountant', true)
    ON CONFLICT (user_id, tenant_id) DO UPDATE SET is_active = true;

    -- fees.collect via explicit per-user grant: 020's
    -- user_effective_permission reads user_permissions directly, so
    -- this works even though the fixture tenants have no tenant_roles
    -- rows provisioned (same pattern as 03's settings.update grant).
    INSERT INTO public.user_permissions (tenant_id, user_id, permission_id, effect, reason)
    SELECT t.id, v_collector, p.id, 'grant', 'fee hardening test fixture'
      FROM (VALUES (v_tenant_a), (v_tenant_b)) AS t(id)
      JOIN public.permissions p ON p.code = 'fees.collect'
    ON CONFLICT (tenant_id, user_id, permission_id) DO NOTHING;

    -- students.status is a 052 column; the 054 trigger re-derives
    -- is_active from it, so seed status='active' explicitly.
    INSERT INTO public.students (id, tenant_id, name, status) VALUES
      (v_student_a, v_tenant_a, 'Fee Test Student A', 'active'),
      (v_student_b, v_tenant_b, 'Fee Test Student B', 'active')
    ON CONFLICT (id) DO NOTHING;

    -- One voucher per student/month (042 ux_fees_student_month).
    -- amount_due 100000.00 / 50000.00 rupees; month is TEXT 'YYYY-MM'.
    INSERT INTO public.fees (id, tenant_id, student_id, month, amount_due, amount_paid) VALUES
      (v_fee_a, v_tenant_a, v_student_a, '2026-12', 100000.00, 0),
      (v_fee_b, v_tenant_b, v_student_b, '2026-12', 50000.00, 0)
    ON CONFLICT (id) DO NOTHING;
  EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'SKIP: cannot seed fee fixtures (%: %)', SQLSTATE, SQLERRM;
    RETURN;
  END;

  -- A pre-existing fee row in the 0aaa… range would break the
  -- cumulative math below; fixture state is asserted, not assumed.
  SELECT amount_due, amount_paid INTO v_due, v_paid FROM public.fees WHERE id = v_fee_a;
  IF NOT FOUND OR v_due <> 100000.00 OR v_paid <> 0 THEN
    RAISE NOTICE 'SKIP: fee fixture A not in expected seed state (due %, paid %) — pre-existing row?', v_due, v_paid;
    RETURN;
  END IF;
  SELECT amount_due, amount_paid INTO v_due, v_paid FROM public.fees WHERE id = v_fee_b;
  IF NOT FOUND OR v_due <> 50000.00 OR v_paid <> 0 THEN
    RAISE NOTICE 'SKIP: fee fixture B not in expected seed state (due %, paid %) — pre-existing row?', v_due, v_paid;
    RETURN;
  END IF;

  -- ── act as the collector for the RPC blocks (1)–(5) ──
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', v_collector::text, 'role', 'authenticated')::text, true);

  -- ── (1a) convergence (sequential): two distinct-key applies add ──
  SELECT public.fee_apply_payment(v_tenant_a, v_fee_a, 20000, v_key_c1, NULL, false) INTO v_r1;
  IF (v_r1->>'duplicate')::boolean IS NOT FALSE
     OR (v_r1->>'new_amount_paid')::numeric <> 200.00 THEN
    RAISE EXCEPTION 'FAIL (1): first apply wrong: %', v_r1;
  END IF;
  SELECT public.fee_apply_payment(v_tenant_a, v_fee_a, 30000, v_key_c2, NULL, false) INTO v_r2;
  IF (v_r2->>'new_amount_paid')::numeric <> 500.00 THEN
    RAISE EXCEPTION 'FAIL (1): second apply did not add (lost update?): %', v_r2;
  END IF;
  v_expected := 500.00;
  SELECT amount_paid INTO v_paid FROM public.fees WHERE id = v_fee_a;
  IF v_paid <> v_expected THEN
    RAISE EXCEPTION 'FAIL (1): fees.amount_paid % <> expected % (lost update)', v_paid, v_expected;
  END IF;
  RAISE NOTICE 'PASS (1a): sequential applies converge (200.00 + 300.00 = 500.00)';

  -- ── (2) idempotent retry ──
  SELECT public.fee_apply_payment(v_tenant_a, v_fee_a, 50000, v_key1, NULL, false) INTO v_r1;
  IF (v_r1->>'duplicate')::boolean IS NOT FALSE THEN
    RAISE EXCEPTION 'FAIL (2): first apply reported duplicate';
  END IF;
  v_expected := 1000.00;
  v_rn1 := v_r1->>'receipt_number';
  SELECT public.fee_apply_payment(v_tenant_a, v_fee_a, 50000, v_key1, NULL, false) INTO v_r2;
  IF (v_r2->>'duplicate')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 'FAIL (2): retry did not return duplicate=true: %', v_r2;
  END IF;
  IF v_r1->>'payment_id' != v_r2->>'payment_id' THEN
    RAISE EXCEPTION 'FAIL (2): retry minted a second payment';
  END IF;
  IF v_r2->>'receipt_number' != v_rn1 THEN
    RAISE EXCEPTION 'FAIL (2): retry returned a different receipt';
  END IF;
  SELECT COUNT(*) INTO v_count FROM public.payments
   WHERE tenant_id = v_tenant_a AND idempotency_key = v_key1;
  IF v_count != 1 THEN
    RAISE EXCEPTION 'FAIL (2): expected 1 payment row, got %', v_count;
  END IF;
  SELECT amount_paid INTO v_paid FROM public.fees WHERE id = v_fee_a;
  IF v_paid <> v_expected THEN
    RAISE EXCEPTION 'FAIL (2): retry moved amount_paid to % (expected %)', v_paid, v_expected;
  END IF;
  RAISE NOTICE 'PASS (2): idempotent retry → single payment (receipt %)', v_rn1;

  -- ── (3) overpayment rejected ──
  BEGIN
    PERFORM public.fee_apply_payment(v_tenant_a, v_fee_a, 999999999, v_key2, NULL, false);
    RAISE EXCEPTION 'FAIL (3): overpayment was accepted';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL (3)%' THEN RAISE; END IF;
    IF SQLERRM NOT LIKE '%overpayment%' THEN
      RAISE EXCEPTION 'FAIL (3): rejected but not as overpayment: %', SQLERRM;
    END IF;
    RAISE NOTICE 'PASS (3): overpayment rejected: %', SQLERRM;
  END;
  SELECT amount_paid INTO v_paid FROM public.fees WHERE id = v_fee_a;
  IF v_paid <> v_expected THEN
    RAISE EXCEPTION 'FAIL (3): rejected overpayment moved amount_paid to %', v_paid;
  END IF;

  -- ── (4) receipt sequence ──
  -- v_rn1 is the receipt minted by (2)'s first apply; the (1) applies
  -- minted the two before it, so the tenant-A sequence sits at R1.
  -- v_key2 is reusable here: the (3) attempt raised before inserting.
  SELECT public.fee_apply_payment(v_tenant_a, v_fee_a, 10000, v_key2, NULL, false) INTO v_r2;
  v_rn2 := v_r2->>'receipt_number';
  v_expected := 1100.00;
  IF v_rn1 = v_rn2 THEN
    RAISE EXCEPTION 'FAIL (4): duplicate receipt numbers %', v_rn1;
  END IF;
  IF v_rn1 !~ '^FEE-[0-9]{4}-[0-9]{6}$' THEN
    RAISE EXCEPTION 'FAIL (4): bad receipt format %', v_rn1;
  END IF;
  IF substring(v_rn2 from '[0-9]{6}$')::int <> substring(v_rn1 from '[0-9]{6}$')::int + 1 THEN
    RAISE EXCEPTION 'FAIL (4): receipts not sequential (% → %)', v_rn1, v_rn2;
  END IF;
  RAISE NOTICE 'PASS (4): receipts unique + sequential (% → %)', v_rn1, v_rn2;

  -- ── (5) cross-tenant isolation ──
  -- Same key as tenant A's (2) payment, but a different tenant AND a
  -- different fee: must mint its own payment (054's key-reuse raise
  -- only fires within one tenant). Same collector, who is a member of
  -- tenant B with fees.collect there too.
  SELECT public.fee_apply_payment(v_tenant_b, v_fee_b, 10000, v_key1, NULL, false) INTO v_r2;
  IF (v_r2->>'duplicate')::boolean IS NOT FALSE THEN
    RAISE EXCEPTION 'FAIL (5): cross-tenant key reuse reported duplicate';
  END IF;
  IF (v_r2->>'payment_id') = (v_r1->>'payment_id') THEN
    RAISE EXCEPTION 'FAIL (5): cross-tenant apply returned tenant A''s payment';
  END IF;
  SELECT COUNT(*) INTO v_count FROM public.payments
   WHERE tenant_id = v_tenant_b AND idempotency_key = v_key1;
  IF v_count != 1 THEN
    RAISE EXCEPTION 'FAIL (5): expected 1 tenant-B payment row, got %', v_count;
  END IF;
  SELECT COUNT(*) INTO v_count FROM public.payments
   WHERE tenant_id = v_tenant_a AND idempotency_key = v_key1;
  IF v_count != 1 THEN
    RAISE EXCEPTION 'FAIL (5): tenant A''s key1 payment disturbed (count %)', v_count;
  END IF;
  SELECT amount_paid INTO v_paid FROM public.fees WHERE id = v_fee_b;
  IF v_paid <> 100.00 THEN
    RAISE EXCEPTION 'FAIL (5): fee B amount_paid % <> 100.00', v_paid;
  END IF;
  RAISE NOTICE 'PASS (5): same key in tenant B mints its own payment (receipt %)', v_r2->>'receipt_number';

  -- ── (6) trigger path: queued payment, draft-then-post ──
  -- Simulates the sync_apply queue drain (offline fee collection).
  -- Runs as superuser (server-side drain path; RLS bypassed, as
  -- service_role is). No trigger on this path branches on auth.uid()
  -- for payments draft→posted, so the role change is behaviour-neutral.
  RESET ROLE;

  -- (6c) negative control: a direct 'posted' insert must still raise
  -- (REG-P0-001 — the original block (6) did exactly this and could
  -- never pass against 034). At this point fee_apply.skip_trigger is
  -- still 'true' from the RPC calls, so trg_payments_fee_apply is a
  -- no-op here; the raise comes from trg_payments_force_draft, and
  -- the subtransaction rollback discards the probe row.
  BEGIN
    INSERT INTO public.payments
      (tenant_id, student_id, fee_id, amount, payment_date, method,
       status, idempotency_key)
    VALUES (v_tenant_a, v_student_a, v_fee_a, 1.00, CURRENT_DATE,
            'cash', 'posted', v_key_probe);
    RAISE EXCEPTION 'FAIL (6): posted-on-insert accepted (REG-P0-001 regression)';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE 'FAIL (6)%' THEN RAISE; END IF;
    IF SQLERRM NOT LIKE '%must be inserted with status ''draft''%' THEN
      RAISE EXCEPTION 'FAIL (6): rejected but not by force-draft: %', SQLERRM;
    END IF;
    RAISE NOTICE 'PASS (6c): direct posted insert still rejected (REG-P0-001 guard holds)';
  END;

  -- TRAP: every fee_apply_payment call above set the transaction-local
  -- GUC fee_apply.skip_trigger='true' (053/054 set it so the trigger
  -- skips rows the RPC already incremented). It stays 'true' for the
  -- rest of THIS transaction — without this reset the trigger below
  -- would silently skip and the increment assertion would fail.
  PERFORM set_config('fee_apply.skip_trigger', 'false', true);
  INSERT INTO public.payments
    (tenant_id, student_id, fee_id, amount, payment_date, method,
     status, idempotency_key)
  VALUES (v_tenant_a, v_student_a, v_fee_a, 250.00, CURRENT_DATE,
          'cash', 'draft', v_key3)
  RETURNING id INTO v_pay6;

  -- Trigger minted the receipt + applied the increment on INSERT.
  SELECT receipt_number INTO v_rn6 FROM public.payments WHERE id = v_pay6;
  IF v_rn6 IS NULL OR v_rn6 !~ '^FEE-[0-9]{4}-[0-9]{6}$' THEN
    RAISE EXCEPTION 'FAIL (6): trigger did not mint a receipt (got %)', v_rn6;
  END IF;
  SELECT amount_paid INTO v_paid FROM public.fees WHERE id = v_fee_a;
  IF v_paid <> v_expected + 250.00 THEN
    RAISE EXCEPTION 'FAIL (6): trigger increment missing: amount_paid % <> expected %', v_paid, v_expected + 250.00;
  END IF;
  RAISE NOTICE 'PASS (6a): draft insert → trigger minted receipt % + increment applied', v_rn6;

  -- Post through the designed flow: draft → posted fires
  -- trg_payments_post → finance_post_payment(), which writes the
  -- canonical ledger row (and stamps posted_at). Without this step
  -- the payment would exist but the ledger would have no entry.
  UPDATE public.payments SET status = 'posted' WHERE id = v_pay6;
  IF (SELECT status FROM public.payments WHERE id = v_pay6) <> 'posted' THEN
    RAISE EXCEPTION 'FAIL (6): draft→posted did not land';
  END IF;
  IF (SELECT posted_at FROM public.payments WHERE id = v_pay6) IS NULL THEN
    RAISE EXCEPTION 'FAIL (6): posted_at not stamped by posting trigger';
  END IF;
  SELECT COUNT(*) INTO v_ledger FROM public.transactions
   WHERE reference_type = 'payment' AND reference_id = v_pay6
     AND kind = 'income' AND category = 'fee'
     AND amount = 250.00 AND status = 'posted';
  IF v_ledger != 1 THEN
    RAISE EXCEPTION 'FAIL (6): expected 1 canonical ledger row for payment %, got %', v_pay6, v_ledger;
  END IF;
  RAISE NOTICE 'PASS (6b): draft→posted wrote the canonical ledger row';

  RAISE NOTICE 'DONE: 08 fee hardening — (1a)(2)(3)(4)(5)(6) passed; (1b) true-concurrency check is MANUAL (see header)';
END $$;

ROLLBACK;
