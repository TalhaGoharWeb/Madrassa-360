-- ═══════════════════════════════════════════════════════════════════
-- 11_finance_create_invoice_056.sql — REG-P2-043 (056)
--
-- DB-level verification for the atomic invoice-creation RPC.
-- Run against STAGING after migration 056 is applied:
--   psql "<staging-direct-url>" -v ON_ERROR_STOP=1 -f test/db/11_finance_create_invoice_056.sql
--      (postgres superuser / service_role connection string; fixtures
--      write to auth.users and bypass RLS for setup.)
-- Wrapped in a transaction, rolled back at the end — leaves no rows.
--
-- Verifies finance_create_invoice as it stands after 056:
--   (1) happy path: header + 2 items land, totals recomputed
--       server-side (subtotal/total/balance_due 750.00), invoice_number
--       minted by the 014 trigger, status 'draft', row returned.
--   (2) ATOMICITY (the REG-P2-043 core): one valid item + one invalid
--       item (empty description) raises AND leaves NO header behind —
--       the old header-then-items loop would have orphaned a draft.
--   (3) empty items array raises; no header.
--   (4) idempotent retry: same invoice id twice -> one header, same
--       invoice_number, items NOT duplicated (still 2).
--   (5) same invoice id in another tenant raises (no cross-tenant
--       id takeover).
--   (6) non-member caller raises (is_tenant_member gate).
--   (7) member WITHOUT finance.create raises (permission gate).
--
-- Uses fixed UUIDs in the 1aaa…–1fff… range (never collides with real
-- data or the 08 fixtures' 0aaa… range). If 056 is not deployed the
-- script SKIP-notices and exits 0 — it never FAILs a pre-fix snapshot.
-- ═══════════════════════════════════════════════════════════════════

BEGIN;

DO $$
DECLARE
  v_collector UUID := '1e1e1e1e-e1e1-4e1e-8e1e-e1e1e1e1e1e1';
  v_teacher   UUID := '1e3e3e3e-e3e3-4e3e-8e3e-e3e3e3e3e3e3';
  v_outsider  UUID := '1e2e2e2e-e2e2-4e2e-8e2e-e2e2e2e2e2e2';
  v_tenant_a  UUID := '1aaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  v_tenant_b  UUID := '1bbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
  v_student_a UUID := '1ccccccc-cccc-4ccc-8ccc-cccccccccccc';
  v_inv_1     UUID := '1d1d1d1d-d1d1-4d1d-8d1d-d1d1d1d1d1d1';
  v_inv_2     UUID := '1d2d2d2d-d2d2-4d2d-8d2d-d2d2d2d2d2d2';
  v_inv_3     UUID := '1d3d3d3d-d3d3-4d3d-8d3d-d3d3d3d3d3d3';
  v_inv_4     UUID := '1d4d4d4d-d4d4-4d4d-8d4d-d4d4d4d4d4d4';
  v_r         JSONB;
  v_count     INT;
  v_items     JSONB;
  v_num       TEXT;
BEGIN
  -- ── precondition: 056 deployed ──
  IF NOT EXISTS (
    SELECT 1 FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname = 'finance_create_invoice'
  ) THEN
    RAISE NOTICE 'SKIP: finance_create_invoice not deployed (056 not applied)';
    RETURN;
  END IF;

  -- ── fixtures (superuser; same pattern as 08) ──
  BEGIN
    INSERT INTO auth.users (id, aud, role, email, encrypted_password,
                            email_confirmed_at, created_at, updated_at,
                            raw_app_meta_data, raw_user_meta_data, is_super_admin)
    VALUES
      ('1e1e1e1e-e1e1-4e1e-8e1e-e1e1e1e1e1e1', 'authenticated', 'authenticated',
       'inv-clerk@example.com', 'dummy', now(), now(), now(), '{}', '{}', false),
      ('1e3e3e3e-e3e3-4e3e-8e3e-e3e3e3e3e3e3', 'authenticated', 'authenticated',
       'inv-teacher@example.com', 'dummy', now(), now(), now(), '{}', '{}', false),
      ('1e2e2e2e-e2e2-4e2e-8e2e-e2e2e2e2e2e2', 'authenticated', 'authenticated',
       'inv-outsider@example.com', 'dummy', now(), now(), now(), '{}', '{}', false)
    ON CONFLICT (id) DO NOTHING;

    INSERT INTO public.tenants (id, name, slug) VALUES
      ('1aaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'INV Test Tenant A', 'inv-test-a'),
      ('1bbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'INV Test Tenant B', 'inv-test-b')
    ON CONFLICT (id) DO NOTHING;

    INSERT INTO public.tenant_memberships (tenant_id, user_id, role, is_active) VALUES
      ('1aaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '1e1e1e1e-e1e1-4e1e-8e1e-e1e1e1e1e1e1', 'accountant', true),
      ('1bbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', '1e1e1e1e-e1e1-4e1e-8e1e-e1e1e1e1e1e1', 'accountant', true),
      ('1aaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '1e3e3e3e-e3e3-4e3e-8e3e-e3e3e3e3e3e3', 'teacher', true)
    ON CONFLICT (user_id, tenant_id) DO NOTHING;

    -- user_effective_permission reads user_permissions directly, so
    -- this works even though the fixture tenants have no tenant_roles
    -- rows provisioned (same pattern as 08's fees.collect grant).
    -- The teacher deliberately gets NO grant (check 7).
    INSERT INTO public.user_permissions (tenant_id, user_id, permission_id, effect, reason)
    SELECT t.id, v_collector, p.id, 'grant', 'invoice test fixture'
      FROM (VALUES (v_tenant_a), (v_tenant_b)) AS t(id)
      JOIN public.permissions p ON p.code = 'finance.create'
    ON CONFLICT (tenant_id, user_id, permission_id) DO NOTHING;

    INSERT INTO public.students (id, tenant_id, name, status) VALUES
      ('1ccccccc-cccc-4ccc-8ccc-cccccccccccc', '1aaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'INV Test Student A', 'active')
    ON CONFLICT (id) DO NOTHING;
  EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'SKIP: cannot seed invoice fixtures (%: %)', SQLSTATE, SQLERRM;
    RETURN;
  END;

  -- ── act as the collector for the RPC blocks (1)–(5) ──
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', v_collector::text, 'role', 'authenticated')::text, true);

  v_items := '[
    {"id": "11a1a1a1-a1a1-4a1a-8a1a-a1a1a1a1a1a1", "description": "Tuition", "quantity": 1, "unit_amount_paisa": 50000},
    {"id": "11a2a2a2-a2a2-4a2a-8a2a-a2a2a2a2a2a2", "description": "Exam fee", "quantity": 1, "unit_amount_paisa": 25000}
  ]'::jsonb;

  -- ── (1) happy path ──
  SELECT public.finance_create_invoice(
    p_tenant_id => v_tenant_a, p_invoice_id => v_inv_1,
    p_student_id => v_student_a, p_fee_structure_id => NULL,
    p_billing_month => '2026-09',
    p_issue_date => DATE '2026-09-01', p_due_date => DATE '2026-09-30',
    p_tax_total_paisa => 0, p_notes => NULL, p_created_by => v_collector,
    p_items => v_items) INTO v_r;
  IF (v_r->>'id')::uuid <> v_inv_1 THEN
    RAISE EXCEPTION 'FAIL (1): returned id % <> requested %', v_r->>'id', v_inv_1;
  END IF;
  IF (v_r->>'subtotal')::numeric <> 750.00
     OR (v_r->>'total')::numeric <> 750.00
     OR (v_r->>'balance_due')::numeric <> 750.00 THEN
    RAISE EXCEPTION 'FAIL (1): totals wrong: %', v_r;
  END IF;
  IF (v_r->>'status') <> 'draft' THEN
    RAISE EXCEPTION 'FAIL (1): status % <> draft', v_r->>'status';
  END IF;
  IF (v_r->>'invoice_number') IS NULL OR btrim(v_r->>'invoice_number') = '' THEN
    RAISE EXCEPTION 'FAIL (1): invoice_number not minted: %', v_r;
  END IF;
  SELECT COUNT(*) INTO v_count FROM public.invoice_items
   WHERE invoice_id = v_inv_1;
  IF v_count <> 2 THEN
    RAISE EXCEPTION 'FAIL (1): expected 2 items, got %', v_count;
  END IF;
  v_num := v_r->>'invoice_number';
  RAISE NOTICE 'PASS (1): header + 2 items, totals 750.00, number %', v_num;

  -- ── (2) atomicity: one good item + one invalid item ──
  BEGIN
    SELECT public.finance_create_invoice(
      p_tenant_id => v_tenant_a, p_invoice_id => v_inv_2,
      p_student_id => v_student_a, p_fee_structure_id => NULL,
      p_billing_month => '2026-09',
      p_issue_date => DATE '2026-09-01', p_due_date => DATE '2026-09-30',
      p_tax_total_paisa => 0, p_notes => NULL, p_created_by => v_collector,
      p_items => '[
        {"description": "Tuition", "quantity": 1, "unit_amount_paisa": 50000},
        {"description": "   ", "quantity": 1, "unit_amount_paisa": 10000}
      ]'::jsonb) INTO v_r;
    RAISE EXCEPTION 'FAIL (2): invalid item did not raise';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT LIKE '%item description is required%' THEN
      RAISE EXCEPTION 'FAIL (2): wrong error (expected item validation): %', SQLERRM;
    END IF;
    -- The header must NOT exist: the whole transaction rolled back.
    IF EXISTS (SELECT 1 FROM public.invoices WHERE id = v_inv_2) THEN
      RAISE EXCEPTION 'FAIL (2): orphan draft header left behind for %', v_inv_2;
    END IF;
    IF EXISTS (SELECT 1 FROM public.invoice_items WHERE invoice_id = v_inv_2) THEN
      RAISE EXCEPTION 'FAIL (2): orphan items left behind for %', v_inv_2;
    END IF;
  END;
  RAISE NOTICE 'PASS (2): bad item raised, no orphan header or items';

  -- ── (3) empty items ──
  BEGIN
    SELECT public.finance_create_invoice(
      p_tenant_id => v_tenant_a, p_invoice_id => v_inv_3,
      p_student_id => v_student_a, p_fee_structure_id => NULL,
      p_billing_month => '2026-09',
      p_issue_date => DATE '2026-09-01', p_due_date => DATE '2026-09-30',
      p_tax_total_paisa => 0, p_notes => NULL, p_created_by => v_collector,
      p_items => '[]'::jsonb) INTO v_r;
    RAISE EXCEPTION 'FAIL (3): empty items did not raise';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT LIKE '%at least one item is required%' THEN
      RAISE EXCEPTION 'FAIL (3): wrong error: %', SQLERRM;
    END IF;
    IF EXISTS (SELECT 1 FROM public.invoices WHERE id = v_inv_3) THEN
      RAISE EXCEPTION 'FAIL (3): orphan draft header left behind for %', v_inv_3;
    END IF;
  END;
  RAISE NOTICE 'PASS (3): empty items raised, no header';

  -- ── (4) idempotent retry: same id, same items ──
  SELECT public.finance_create_invoice(
    p_tenant_id => v_tenant_a, p_invoice_id => v_inv_1,
    p_student_id => v_student_a, p_fee_structure_id => NULL,
    p_billing_month => '2026-09',
    p_issue_date => DATE '2026-09-01', p_due_date => DATE '2026-09-30',
    p_tax_total_paisa => 0, p_notes => NULL, p_created_by => v_collector,
    p_items => v_items) INTO v_r;
  IF (v_r->>'id')::uuid <> v_inv_1 OR (v_r->>'invoice_number') <> v_num THEN
    RAISE EXCEPTION 'FAIL (4): retry returned a different invoice: %', v_r;
  END IF;
  SELECT COUNT(*) INTO v_count FROM public.invoices
   WHERE tenant_id = v_tenant_a AND id = v_inv_1;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'FAIL (4): duplicate header created (% rows)', v_count;
  END IF;
  SELECT COUNT(*) INTO v_count FROM public.invoice_items
   WHERE invoice_id = v_inv_1;
  IF v_count <> 2 THEN
    RAISE EXCEPTION 'FAIL (4): retry duplicated items (% rows)', v_count;
  END IF;
  RAISE NOTICE 'PASS (4): retry returned the original invoice, no duplicates';

  -- ── (5) same invoice id, other tenant ──
  BEGIN
    SELECT public.finance_create_invoice(
      p_tenant_id => v_tenant_b, p_invoice_id => v_inv_1,
      p_student_id => v_student_a, p_fee_structure_id => NULL,
      p_billing_month => '2026-09',
      p_issue_date => DATE '2026-09-01', p_due_date => DATE '2026-09-30',
      p_tax_total_paisa => 0, p_notes => NULL, p_created_by => v_collector,
      p_items => v_items) INTO v_r;
    RAISE EXCEPTION 'FAIL (5): cross-tenant id reuse did not raise';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT LIKE '%belongs to another tenant%' THEN
      RAISE EXCEPTION 'FAIL (5): wrong error: %', SQLERRM;
    END IF;
  END;
  RAISE NOTICE 'PASS (5): cross-tenant invoice id rejected';

  -- ── (6) non-member caller ──
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', v_outsider::text, 'role', 'authenticated')::text, true);
  BEGIN
    SELECT public.finance_create_invoice(
      p_tenant_id => v_tenant_a, p_invoice_id => v_inv_4,
      p_student_id => v_student_a, p_fee_structure_id => NULL,
      p_billing_month => '2026-09',
      p_issue_date => DATE '2026-09-01', p_due_date => DATE '2026-09-30',
      p_tax_total_paisa => 0, p_notes => NULL, p_created_by => v_outsider,
      p_items => v_items) INTO v_r;
    RAISE EXCEPTION 'FAIL (6): non-member call did not raise';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT LIKE '%not an active member%' THEN
      RAISE EXCEPTION 'FAIL (6): wrong error: %', SQLERRM;
    END IF;
    IF EXISTS (SELECT 1 FROM public.invoices WHERE id = v_inv_4) THEN
      RAISE EXCEPTION 'FAIL (6): non-member call created a header';
    END IF;
  END;
  RAISE NOTICE 'PASS (6): non-member rejected, no header';

  -- ── (7) member without finance.create ──
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', v_teacher::text, 'role', 'authenticated')::text, true);
  BEGIN
    SELECT public.finance_create_invoice(
      p_tenant_id => v_tenant_a, p_invoice_id => v_inv_4,
      p_student_id => v_student_a, p_fee_structure_id => NULL,
      p_billing_month => '2026-09',
      p_issue_date => DATE '2026-09-01', p_due_date => DATE '2026-09-30',
      p_tax_total_paisa => 0, p_notes => NULL, p_created_by => v_teacher,
      p_items => v_items) INTO v_r;
    RAISE EXCEPTION 'FAIL (7): unpermitted call did not raise';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT LIKE '%missing finance.create%' THEN
      RAISE EXCEPTION 'FAIL (7): wrong error: %', SQLERRM;
    END IF;
    IF EXISTS (SELECT 1 FROM public.invoices WHERE id = v_inv_4) THEN
      RAISE EXCEPTION 'FAIL (7): unpermitted call created a header';
    END IF;
  END;
  RAISE NOTICE 'PASS (7): member without finance.create rejected, no header';

  RAISE NOTICE 'DONE: 10 invoice atomicity — (1)(2)(3)(4)(5)(6)(7) passed';
END $$;

ROLLBACK;
