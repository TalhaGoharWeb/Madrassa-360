-- ═══════════════════════════════════════════════════════════════════
-- 085_wave_d_lows.sql — Wave D: security + code Lows
-- (deep audit 2026-12-13, Areas 1-2) + Wave C deferred aggregate.
--
-- APPLY ORDER: after 084. Apply BEFORE shipping the Wave-D client
-- (the client falls back gracefully for the two new fee RPCs, but
-- PIN/secure-storage and edge changes are independent).
-- Idempotent: CREATE OR REPLACE, IF NOT EXISTS, NOT VALID checks,
-- schema_migrations ON CONFLICT DO NOTHING. 065/066 posture
-- preserved: no oracle function is touched; new functions revoke
-- PUBLIC/anon and grant authenticated (+service_role where the
-- 082 pattern does).
--
-- Contents:
--  1. fee_paid_totals_by_student + outstanding_fee_ids aggregates
--     (SECURITY DEFINER, auth + membership + fees.view/collect,
--     guardian-of-own-children preserved). Replaces the client's
--     full fee-row download AND its live-broken status filter
--     (live fees has NO status column — 082 lesson; verified
--     against the migration chain: fees columns used here are
--     tenant_id/student_id/amount_due/amount_paid/deleted_at).
--  2. sync_apply (081 verbatim + 085): cross-tenant already_exists
--     no longer leaks server_revision; results/attendance scope
--     checks BOTH existing and payload class (scope-move).
--  3. sync_apply_idempotent (084 verbatim + 085): dedupe result
--     replays only to the applying user (applied_by).
--  4. Hostel/transport capacity guards lock the parent row
--     (FOR UPDATE) — count-then-insert race closed.
--  5. Input bounds: amount caps, real YYYY-MM months, future-date
--     guard triggers, certificate issue-date bounds (mint RPC +
--     trigger). NOT VALID / guarded so dirty legacy rows or a
--     missing legacy column never fail the whole file.
--  6. custom_values jsonb shape/size CHECKs (students/staff).
--  7. documents bucket: 084 already reports/deletes loudly; the
--     check is repeated so a missed 084 warning re-surfaces.
--     Verify by hand: SELECT id, public FROM storage.buckets
--     WHERE id = 'documents';  (objects = user data; remove via
--     Storage API/dashboard only, never SQL.)
--
-- NOT in this file (documented decisions, docs/SECURITY_NOTES.md):
--  * SEC-M8 column-level REVOKE on students/staff — needs a client
--    wave (every select(*) breaks); plan recorded, not built.
--  * export-tenant live function — owner decision, untouched.
-- ═══════════════════════════════════════════════════════════════════

BEGIN;

-- ── 1a. Paid totals per student (installment baseline) ──────────
CREATE OR REPLACE FUNCTION public.fee_paid_totals_by_student(
  p_tenant_id UUID,
  p_student_ids UUID[]
)
RETURNS TABLE (student_id UUID, total_paid NUMERIC)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '42501';
  END IF;
  IF p_student_ids IS NULL OR cardinality(p_student_ids) = 0 THEN
    RETURN;
  END IF;
  IF cardinality(p_student_ids) > 2000 THEN
    RAISE EXCEPTION 'too many student ids' USING ERRCODE = '22023';
  END IF;
  -- Membership + permission, OR guardian of EVERY requested
  -- student (parent-portal read of own children, 069 posture).
  IF NOT public.is_platform_admin()
     AND NOT (
       public.is_tenant_member(p_tenant_id)
       AND (public.tenant_has_permission(p_tenant_id, 'fees.view')
            OR public.tenant_has_permission(p_tenant_id, 'fees.collect'))
     )
     AND EXISTS (
       SELECT 1 FROM unnest(p_student_ids) AS sid
        WHERE NOT EXISTS (
          SELECT 1 FROM public.students s
           WHERE s.id = sid
             AND s.tenant_id = p_tenant_id
             AND s.parent_user_id = auth.uid()
        )
     ) THEN
    RAISE EXCEPTION 'fees.view permission required'
      USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
    SELECT f.student_id, COALESCE(SUM(f.amount_paid), 0)
      FROM public.fees f
     WHERE f.tenant_id = p_tenant_id
       AND f.deleted_at IS NULL
       AND f.student_id = ANY (p_student_ids)
     GROUP BY f.student_id;
END;
$$;

REVOKE ALL ON FUNCTION
  public.fee_paid_totals_by_student(UUID, UUID[]) FROM PUBLIC;
REVOKE ALL ON FUNCTION
  public.fee_paid_totals_by_student(UUID, UUID[]) FROM anon;
GRANT EXECUTE ON FUNCTION
  public.fee_paid_totals_by_student(UUID, UUID[])
  TO authenticated, service_role;

-- ── 1b. Outstanding fee ids (dues list) ─────────────────────────
-- amount_paid < amount_due is not expressible in PostgREST and
-- live fees has no status column to filter on (082 lesson).
CREATE OR REPLACE FUNCTION public.outstanding_fee_ids(
  p_tenant_id UUID
)
RETURNS TABLE (fee_id UUID)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '42501';
  END IF;
  IF NOT public.is_platform_admin()
     AND NOT (
       public.is_tenant_member(p_tenant_id)
       AND (public.tenant_has_permission(p_tenant_id, 'fees.view')
            OR public.tenant_has_permission(p_tenant_id, 'fees.collect'))
     ) THEN
    RAISE EXCEPTION 'fees.view permission required'
      USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
    SELECT f.id
      FROM public.fees f
     WHERE f.tenant_id = p_tenant_id
       AND f.deleted_at IS NULL
       AND f.amount_paid < f.amount_due
     ORDER BY f.due_date, f.id;
END;
$$;

REVOKE ALL ON FUNCTION public.outstanding_fee_ids(UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.outstanding_fee_ids(UUID) FROM anon;
GRANT EXECUTE ON FUNCTION public.outstanding_fee_ids(UUID)
  TO authenticated, service_role;

-- ── 2. sync_apply: 081 verbatim + oracle/scope-move fixes ───────
CREATE OR REPLACE FUNCTION public.sync_apply(
  p_entity        TEXT,
  p_entity_id     UUID,
  p_base_revision INT,
  p_payload       JSONB,
  p_op            TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_entity       TEXT;
  v_financial    BOOLEAN;
  v_id           UUID;
  v_tenant       UUID;
  v_row_tenant   UUID;
  v_cur_revision INT;
  v_deleted_at   TIMESTAMPTZ;
  v_row          JSONB;
  v_new_revision INT;
  v_sv           BIGINT;
  v_uid          UUID;
  v_found        BOOLEAN;
  v_rows         INT;
  v_cols         TEXT;
  v_sel          TEXT;
  v_ins_cols     TEXT;
  v_ins_sel      TEXT;
  v_stamp        TEXT;
  v_has_updated_by BOOLEAN;
  v_has_updated_at BOOLEAN;
  v_perm         TEXT;
  v_class_id     UUID;
  v_constraint   TEXT;
  v_account      UUID;
  v_amount       NUMERIC;
BEGIN
  v_uid := auth.uid();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'sync: unauthenticated';
  END IF;

  IF p_op NOT IN ('insert', 'update', 'delete') THEN
    RAISE EXCEPTION 'sync: unknown op %', p_op;
  END IF;

  -- ── 1) whitelist p_entity via CASE — no dynamic table names ──
  CASE p_entity
    WHEN 'darjas'               THEN v_entity := 'darjas';
    WHEN 'classes'              THEN v_entity := 'classes';
    WHEN 'students'             THEN v_entity := 'students';
    WHEN 'staff'                THEN v_entity := 'staff';
    WHEN 'attendance'           THEN v_entity := 'attendance';
    WHEN 'fees'                 THEN v_entity := 'fees';
    WHEN 'exams'                THEN v_entity := 'exams';
    WHEN 'results'              THEN v_entity := 'results';
    WHEN 'announcements'        THEN v_entity := 'announcements';
    WHEN 'darja_sections'       THEN v_entity := 'darja_sections';
    WHEN 'library_books'        THEN v_entity := 'library_books';
    WHEN 'book_issues'          THEN v_entity := 'book_issues';
    WHEN 'finance_transactions' THEN v_entity := 'finance_transactions';
    WHEN 'accounts'             THEN v_entity := 'accounts';
    WHEN 'fee_structures'       THEN v_entity := 'fee_structures';
    WHEN 'fee_items'            THEN v_entity := 'fee_items';
    WHEN 'invoices'             THEN v_entity := 'invoices';
    WHEN 'invoice_items'        THEN v_entity := 'invoice_items';
    WHEN 'payments'             THEN v_entity := 'payments';
    WHEN 'payment_allocations'  THEN v_entity := 'payment_allocations';
    WHEN 'refunds'              THEN v_entity := 'refunds';
    WHEN 'discounts'            THEN v_entity := 'discounts';
    WHEN 'scholarships'         THEN v_entity := 'scholarships';
    WHEN 'expenses'             THEN v_entity := 'expenses';
    WHEN 'income'               THEN v_entity := 'income';
    WHEN 'transactions'         THEN v_entity := 'transactions';
    ELSE RAISE EXCEPTION 'sync: unknown entity %', p_entity;
  END CASE;

  -- ── 1b) permission map — fail closed on unknown (entity, op) ──
  v_perm := public.sync_required_permission(p_entity, p_op);
  IF v_perm IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'forbidden:unknown_entity_or_op');
  END IF;

  v_financial := v_entity IN (
    'accounts','fee_structures','fee_items','invoices','invoice_items',
    'payments','payment_allocations','refunds','discounts','scholarships',
    'expenses','income','transactions'
  );

  SELECT
    EXISTS (SELECT 1 FROM information_schema.columns
             WHERE table_schema='public' AND table_name=v_entity AND column_name='updated_by'),
    EXISTS (SELECT 1 FROM information_schema.columns
             WHERE table_schema='public' AND table_name=v_entity AND column_name='updated_at')
    INTO v_has_updated_by, v_has_updated_at;


  -- ── 2) INSERT ──────────────────────────────────────────────
  IF p_op = 'insert' THEN
    v_id := COALESCE(p_entity_id, NULLIF(p_payload->>'id','')::UUID, gen_random_uuid());

    -- 033: tenant + membership FIRST, before any existence probe.
    v_tenant := NULLIF(p_payload->>'tenant_id','')::UUID;
    IF v_tenant IS NULL THEN
      RETURN jsonb_build_object('ok', false, 'reason', 'forbidden:missing_tenant');
    END IF;
    IF NOT (public.is_platform_admin() OR public.is_tenant_member(v_tenant)) THEN
      RETURN jsonb_build_object('ok', false, 'reason', 'forbidden:not_member');
    END IF;
    IF NOT public.tenant_has_permission(v_tenant, v_perm) THEN
      RETURN jsonb_build_object('ok', false, 'reason', 'forbidden:missing_permission',
                                'permission', v_perm);
    END IF;

    IF v_entity IN ('results', 'attendance') THEN
      BEGIN
        v_class_id := NULLIF(p_payload->>'class_id','')::UUID;
      EXCEPTION WHEN OTHERS THEN
        v_class_id := NULL;
      END;
      IF NOT public.sync_scope_ok(v_tenant, v_perm, v_class_id) THEN
        RETURN jsonb_build_object('ok', false, 'reason', 'forbidden:scope');
      END IF;
    END IF;

    EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I WHERE id = $1)', v_entity)
      INTO v_found USING v_id;
    IF v_found THEN
      -- 033: only reveal the row when it belongs to the caller's tenant
      -- (or the caller is a platform admin). Cross-tenant UUID probes
      -- get a bare reason — no data.
      EXECUTE format(
        'SELECT t.tenant_id, t.revision, ' ||
        'CASE WHEN $2 OR t.tenant_id = $3 THEN to_jsonb(t) END ' ||
        'FROM public.%I t WHERE t.id = $1', v_entity)
        INTO v_row_tenant, v_cur_revision, v_row
        USING v_id, public.is_platform_admin(), v_tenant;
      -- 085 (SEC Low, existence oracle): a cross-tenant probe
      -- learns neither the row nor its revision. Existence itself
      -- cannot be hidden (the insert would PK-collide), but the
      -- revision was free information about another tenant's row.
      IF v_row IS NULL THEN
        RETURN jsonb_build_object('ok', false, 'reason', 'already_exists',
                                  'financial', v_financial);
      END IF;
      RETURN jsonb_build_object('ok', false, 'reason', 'already_exists',
                                'server_revision', v_cur_revision,
                                'server_row', v_row,
                                'financial', v_financial);
    END IF;

    -- 081 (SYNC-C4): manual ledger insert guard. Only a DRAFT manual
    -- entry may enter through sync; posting is the separate draft ->
    -- posted update below, exactly like payments. The 034 triggers
    -- (force-draft, transition graph, posted/void immutability) stay
    -- the backstop — these checks return a structured forbidden
    -- reason instead of raising, so the client dead-letters with an
    -- honest error instead of burning transport retries.
    IF v_entity = 'transactions' THEN
      IF COALESCE(p_payload->>'status', 'draft') <> 'draft' THEN
        RETURN jsonb_build_object('ok', false,
          'reason', 'forbidden:manual_ledger_must_start_draft',
          'financial', TRUE);
      END IF;
      -- A sync-created ledger row is manual by definition. Claiming a
      -- payment/refund/expense/income/invoice reference would pose as
      -- a posting-trigger row and double-count that document.
      IF COALESCE(p_payload->>'reference_type', 'manual') <> 'manual' THEN
        RETURN jsonb_build_object('ok', false,
          'reason', 'forbidden:manual_ledger_reference_type',
          'financial', TRUE);
      END IF;
      IF COALESCE(p_payload->>'kind', '')
           NOT IN ('income', 'expense', 'transfer') THEN
        RETURN jsonb_build_object('ok', false,
          'reason', 'forbidden:manual_ledger_kind',
          'financial', TRUE);
      END IF;
      IF COALESCE(btrim(p_payload->>'category'), '') = '' THEN
        RETURN jsonb_build_object('ok', false,
          'reason', 'forbidden:manual_ledger_category',
          'financial', TRUE);
      END IF;
      BEGIN
        v_amount := NULLIF(p_payload->>'amount', '')::NUMERIC;
      EXCEPTION WHEN OTHERS THEN
        v_amount := NULL;
      END;
      IF v_amount IS NULL OR v_amount <= 0 THEN
        RETURN jsonb_build_object('ok', false,
          'reason', 'forbidden:manual_ledger_amount',
          'financial', TRUE);
      END IF;
      -- account_id is a plain FK to accounts(id) with no tenant
      -- component: prove the account belongs to this tenant.
      BEGIN
        v_account := NULLIF(p_payload->>'account_id', '')::UUID;
      EXCEPTION WHEN OTHERS THEN
        RETURN jsonb_build_object('ok', false,
          'reason', 'forbidden:manual_ledger_account',
          'financial', TRUE);
      END;
      IF v_account IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.accounts a
         WHERE a.id = v_account AND a.tenant_id = v_tenant
      ) THEN
        RETURN jsonb_build_object('ok', false,
          'reason', 'forbidden:manual_ledger_account',
          'financial', TRUE);
      END IF;
      -- Stamp provenance server-side: never client-claimed.
      p_payload := p_payload || jsonb_build_object(
        'reference_type', 'manual',
        'reference_id', NULL,
        'created_by', v_uid,
        'approved_by', NULL,
        'posted_at', NULL);
    END IF;

    SELECT
      string_agg(quote_ident(c.column_name), ', ' ORDER BY c.ordinal_position),
      string_agg('p.' || quote_ident(c.column_name), ', ' ORDER BY c.ordinal_position)
      INTO v_ins_cols, v_ins_sel
      FROM information_schema.columns c
     WHERE c.table_schema = 'public'
       AND c.table_name   = v_entity
       AND c.is_generated = 'NEVER'
       AND c.column_name NOT IN
             ('id','revision','server_version','updated_by','deleted_at')
       AND p_payload ? c.column_name;

    IF v_ins_cols IS NULL THEN
      RAISE EXCEPTION 'sync: insert payload carries no writable columns';
    END IF;

    -- 057 (REG-P2-054): a students unique_violation (052 indexes)
    -- must SURFACE as a parked conflict, not raise: the transport
    -- maps a raised PostgREST error to null (transport failure), so
    -- the op would burn retries forever and never reach the review
    -- UI. Other entities keep the old raise behaviour.
    BEGIN
      EXECUTE format(
        'INSERT INTO public.%I (id, %s, revision, updated_by) ' ||
        'SELECT $2, %s, 1, $3 ' ||
        'FROM jsonb_populate_record(NULL::public.%I, $1) AS p ' ||
        'RETURNING revision',
        v_entity, v_ins_cols, v_ins_sel, v_entity)
        INTO v_new_revision
        USING p_payload, v_id, v_uid;
    EXCEPTION WHEN unique_violation THEN
      GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
      IF v_entity = 'students' THEN
        RETURN public.student_unique_violation_conflict(
          v_tenant, p_payload, v_constraint);
      END IF;
      -- PHASE 13c: another device already created this student's
      -- register row for (date, timing) under a different id. Surface
      -- it as already_exists with the server row so the client merges
      -- the two marks deterministically instead of dead-lettering.
      IF v_entity = 'attendance' THEN
        v_row := public.attendance_unique_violation_conflict(
          v_tenant, p_payload, v_id);
        IF v_row IS NOT NULL THEN
          RETURN v_row;
        END IF;
      END IF;
      RAISE;
    END;

    RETURN jsonb_build_object('ok', true, 'new_revision', v_new_revision, 'id', v_id);
  END IF;


  -- ── update / delete share the fetch + guards ────────────────
  IF p_base_revision IS NULL THEN
    RAISE EXCEPTION 'sync: base_revision is required for %', p_op;
  END IF;

  EXECUTE format(
    'SELECT t.revision, t.tenant_id, t.deleted_at, to_jsonb(t) ' ||
    'FROM public.%I t WHERE t.id = $1', v_entity)
    INTO v_cur_revision, v_tenant, v_deleted_at, v_row
    USING p_entity_id;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows = 0 THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_found');
  END IF;

  -- 033: tenant_id comes from the EXISTING row; rows outside the
  -- caller's access return 'not_found' (closes the exists-vs-forbidden
  -- oracle; previously this raised a distinguishing exception).
  IF NOT (public.is_platform_admin() OR public.is_tenant_member(v_tenant)) THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_found');
  END IF;

  IF NOT public.tenant_has_permission(v_tenant, v_perm) THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'forbidden:missing_permission',
                              'permission', v_perm);
  END IF;

  IF v_entity IN ('results', 'attendance') THEN
    -- 085 (SEC Low, scope-move): BOTH the existing row's class
    -- and the payload's class must be in scope. Checking only
    -- one let a class-scoped teacher move a mark / result INTO
    -- a class outside their scope (or out of one they own).
    BEGIN
      v_class_id := NULLIF(v_row->>'class_id','')::UUID;
    EXCEPTION WHEN OTHERS THEN
      v_class_id := NULL;
    END;
    IF NOT public.sync_scope_ok(v_tenant, v_perm, v_class_id) THEN
      RETURN jsonb_build_object('ok', false, 'reason', 'forbidden:scope');
    END IF;
    IF p_op = 'update' AND p_payload ? 'class_id' THEN
      BEGIN
        v_class_id := NULLIF(p_payload->>'class_id','')::UUID;
      EXCEPTION WHEN OTHERS THEN
        RETURN jsonb_build_object('ok', false, 'reason', 'forbidden:scope');
      END;
      IF NOT public.sync_scope_ok(v_tenant, v_perm, v_class_id) THEN
        RETURN jsonb_build_object('ok', false, 'reason', 'forbidden:scope');
      END IF;
    END IF;
  END IF;

  IF v_deleted_at IS NOT NULL THEN
    IF p_op = 'delete' THEN
      RETURN jsonb_build_object('ok', false, 'reason', 'already_deleted',
                                'server_revision', v_cur_revision,
                                'server_row', v_row,
                                'financial', v_financial);
    END IF;
    RETURN jsonb_build_object('ok', false, 'reason', 'deleted',
                              'server_revision', v_cur_revision,
                              'server_row', v_row,
                              'financial', v_financial);
  END IF;

  -- Pre-check (fast path); the write itself is predicated on the
  -- revision below, which is the atomic guarantee.
  IF v_cur_revision IS DISTINCT FROM p_base_revision THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'conflict',
                              'server_revision', v_cur_revision,
                              'server_row', v_row,
                              'financial', v_financial);
  END IF;

  -- 081 (SYNC-C4): manual ledger update/delete guard. Only a DRAFT
  -- MANUAL row may be edited, posted, voided or (soft-)deleted
  -- through sync. Posting-trigger rows (reference_type payment /
  -- refund / expense / income / invoice) and posted/void rows are
  -- immutable here — corrections are reversal entries, never edits.
  -- The 034 transition guard + 014 immutability guard remain the
  -- backstop for every other write path.
  IF v_entity = 'transactions' THEN
    IF COALESCE(v_row->>'reference_type', 'manual') <> 'manual' THEN
      RETURN jsonb_build_object('ok', false,
        'reason', 'forbidden:ledger_row_not_manual',
        'financial', TRUE);
    END IF;
    IF COALESCE(v_row->>'status', '') <> 'draft' THEN
      RETURN jsonb_build_object('ok', false,
        'reason', 'forbidden:manual_ledger_not_draft',
        'financial', TRUE);
    END IF;
    IF p_op = 'update' THEN
      IF COALESCE(p_payload->>'reference_type', 'manual') <> 'manual' THEN
        RETURN jsonb_build_object('ok', false,
          'reason', 'forbidden:manual_ledger_reference_type',
          'financial', TRUE);
      END IF;
      IF p_payload ? 'status'
         AND COALESCE(p_payload->>'status', '')
               NOT IN ('draft', 'posted', 'void') THEN
        RETURN jsonb_build_object('ok', false,
          'reason', 'forbidden:manual_ledger_status',
          'financial', TRUE);
      END IF;
      IF p_payload ? 'kind'
         AND COALESCE(p_payload->>'kind', '')
               NOT IN ('income', 'expense', 'transfer') THEN
        RETURN jsonb_build_object('ok', false,
          'reason', 'forbidden:manual_ledger_kind',
          'financial', TRUE);
      END IF;
      IF p_payload ? 'amount' THEN
        BEGIN
          v_amount := NULLIF(p_payload->>'amount', '')::NUMERIC;
        EXCEPTION WHEN OTHERS THEN
          v_amount := NULL;
        END;
        IF v_amount IS NULL OR v_amount <= 0 THEN
          RETURN jsonb_build_object('ok', false,
            'reason', 'forbidden:manual_ledger_amount',
            'financial', TRUE);
        END IF;
      END IF;
      IF p_payload ? 'account_id' THEN
        BEGIN
          v_account := NULLIF(p_payload->>'account_id', '')::UUID;
        EXCEPTION WHEN OTHERS THEN
          RETURN jsonb_build_object('ok', false,
            'reason', 'forbidden:manual_ledger_account',
            'financial', TRUE);
        END;
        IF v_account IS NOT NULL AND NOT EXISTS (
          SELECT 1 FROM public.accounts a
           WHERE a.id = v_account AND a.tenant_id = v_tenant
        ) THEN
          RETURN jsonb_build_object('ok', false,
            'reason', 'forbidden:manual_ledger_account',
            'financial', TRUE);
        END IF;
      END IF;
      -- Provenance is not client-editable; posted_at is stamped by
      -- the server at the moment of posting, never claimed.
      p_payload := (p_payload - 'created_by' - 'approved_by')
        || jsonb_build_object(
             'reference_type', 'manual',
             'reference_id', NULL);
      IF p_payload->>'status' = 'posted' THEN
        p_payload := p_payload
          || jsonb_build_object('posted_at', now());
      ELSE
        p_payload := p_payload - 'posted_at';
      END IF;
    END IF;
  END IF;

  v_stamp := '';
  IF v_has_updated_by THEN v_stamp := v_stamp || ', updated_by = $3'; END IF;
  IF v_has_updated_at THEN v_stamp := v_stamp || ', updated_at = now()'; END IF;
  v_stamp := v_stamp || ', server_version = $4';


  -- ── 3) UPDATE ──────────────────────────────────────────────
  -- 033: atomic — the revision predicate is part of the UPDATE.
  IF p_op = 'update' THEN
    SELECT
      string_agg(quote_ident(c.column_name), ', ' ORDER BY c.ordinal_position),
      string_agg('p.' || quote_ident(c.column_name), ', ' ORDER BY c.ordinal_position)
      INTO v_cols, v_sel
      FROM information_schema.columns c
     WHERE c.table_schema = 'public'
       AND c.table_name   = v_entity
       AND c.is_generated = 'NEVER'
       AND c.column_name NOT IN
             ('id','tenant_id','revision','server_version',
              'updated_by','deleted_at','created_at','updated_at')
       AND p_payload ? c.column_name;

    IF v_cols IS NULL THEN
      RETURN jsonb_build_object('ok', true, 'new_revision', v_cur_revision);
    END IF;

    v_sv := nextval('public.sync_server_version_seq');
    -- 057 (REG-P2-054): same surfacing as the INSERT branch — renaming
    -- a student onto a taken roll_no / identity is the same
    -- invisible-retry bug. The lookup merges the payload over the
    -- existing row (v_row || p_payload) for the effective new values.
    BEGIN
      EXECUTE format(
        'UPDATE public.%I t SET (%s) = ' ||
        '(SELECT %s FROM jsonb_populate_record(NULL::public.%I, $1) AS p)' ||
        '%s WHERE t.id = $2 AND t.revision = $5 RETURNING t.revision',
        v_entity, v_cols, v_sel, v_entity, v_stamp)
        INTO v_new_revision
        USING p_payload, p_entity_id, v_uid, v_sv, p_base_revision;
    EXCEPTION WHEN unique_violation THEN
      GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
      IF v_entity = 'students' THEN
        RETURN public.student_unique_violation_conflict(
          v_tenant, v_row || p_payload, v_constraint);
      END IF;
      -- PHASE 13c: same duplicate-register surfacing as INSERT; the
      -- effective values merge the payload over the existing row.
      IF v_entity = 'attendance' THEN
        v_row := public.attendance_unique_violation_conflict(
          v_tenant, v_row || p_payload, p_entity_id);
        IF v_row IS NOT NULL THEN
          RETURN v_row;
        END IF;
      END IF;
      RAISE;
    END;
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    IF v_rows = 0 THEN
      -- Lost the race between the pre-check and the write: re-read and
      -- report a conflict with fresh server state.
      EXECUTE format(
        'SELECT t.revision, to_jsonb(t) FROM public.%I t WHERE t.id = $1', v_entity)
        INTO v_cur_revision, v_row
        USING p_entity_id;
      RETURN jsonb_build_object('ok', false, 'reason', 'conflict',
                                'server_revision', v_cur_revision,
                                'server_row', v_row,
                                'financial', v_financial);
    END IF;

    RETURN jsonb_build_object('ok', true, 'new_revision', v_new_revision);
  END IF;


  -- ── 4) DELETE (soft) ───────────────────────────────────────
  -- 033: atomic — predicated on the revision like UPDATE.
  v_stamp := '';
  IF v_has_updated_by THEN v_stamp := v_stamp || ', updated_by = $2'; END IF;
  IF v_has_updated_at THEN v_stamp := v_stamp || ', updated_at = now()'; END IF;
  v_stamp := v_stamp || ', server_version = $3';

  v_sv := nextval('public.sync_server_version_seq');
  EXECUTE format(
    'UPDATE public.%I t SET deleted_at = now()%s ' ||
    'WHERE t.id = $1 AND t.revision = $4 RETURNING t.revision',
    v_entity, v_stamp)
    INTO v_new_revision
    USING p_entity_id, v_uid, v_sv, p_base_revision;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows = 0 THEN
    EXECUTE format(
      'SELECT t.revision, to_jsonb(t) FROM public.%I t WHERE t.id = $1', v_entity)
      INTO v_cur_revision, v_row
      USING p_entity_id;
    RETURN jsonb_build_object('ok', false, 'reason', 'conflict',
                              'server_revision', v_cur_revision,
                              'server_row', v_row,
                              'financial', v_financial);
  END IF;

  RETURN jsonb_build_object('ok', true, 'new_revision', v_new_revision);
END;
$$;

COMMENT ON FUNCTION public.sync_apply(TEXT, UUID, INT, JSONB, TEXT) IS
  '085 (SEC Lows, base 081): cross-tenant already_exists leaks no '
  'server_revision; results/attendance scope checks both existing '
  'and payload class_id (scope-move closed). Manual-ledger guard '
  'and all 081 behaviour unchanged.';

REVOKE ALL ON FUNCTION
  public.sync_apply(TEXT, UUID, INT, JSONB, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION
  public.sync_apply(TEXT, UUID, INT, JSONB, TEXT) FROM anon;
GRANT EXECUTE ON FUNCTION
  public.sync_apply(TEXT, UUID, INT, JSONB, TEXT)
  TO authenticated, service_role;

-- ── 3. Dedupe result only for the applying user ─────────────────
ALTER TABLE public.sync_applied_ops
  ADD COLUMN IF NOT EXISTS applied_by UUID;

CREATE OR REPLACE FUNCTION public.sync_apply_idempotent(
  p_entity        TEXT,
  p_entity_id     UUID,
  p_base_revision INT,
  p_payload       JSONB,
  p_op            TEXT,
  p_operation_id  TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_existing   RECORD;
  v_result     JSONB;
  v_tenant     UUID;
  v_fingerprint TEXT;
BEGIN
  -- Fast path: no operation id → straight through (old clients),
  -- still stamped with server_time for clock correction.
  IF p_operation_id IS NULL OR p_operation_id = '' THEN
    RETURN public.sync_apply(
      p_entity, p_entity_id, p_base_revision, p_payload, p_op)
      || jsonb_build_object('server_time', now());
  END IF;

  BEGIN
    v_tenant := NULLIF(p_payload->>'tenant_id', '')::UUID;
  EXCEPTION WHEN OTHERS THEN
    v_tenant := NULL;
  END;

  -- No usable tenant: cannot scope or lock; sync_apply enforces auth.
  IF v_tenant IS NULL THEN
    RETURN public.sync_apply(
      p_entity, p_entity_id, p_base_revision, p_payload, p_op)
      || jsonb_build_object('server_time', now());
  END IF;

  -- 084 race fix: serialise check-apply-record for this operation.
  -- A concurrent retry waits here, then sees the stored row below.
  PERFORM pg_advisory_xact_lock(
    hashtext(v_tenant::TEXT), hashtext(p_operation_id));

  v_fingerprint := md5(
    p_entity || '|' || COALESCE(p_entity_id::TEXT, '') || '|' ||
    p_op || '|' || COALESCE(p_base_revision::TEXT, '') || '|' ||
    COALESCE(p_payload::TEXT, ''));

  SELECT result, entity, entity_id, request_fingerprint, applied_by
    INTO v_existing
    FROM public.sync_applied_ops
   WHERE tenant_id = v_tenant
     AND operation_id = p_operation_id;

  IF FOUND THEN
    -- Auth BEFORE returning anything about the stored row (054).
    IF NOT public.is_tenant_member(v_tenant) THEN
      RAISE EXCEPTION 'sync_apply_idempotent: not an active member of tenant';
    END IF;
    -- 084 scope fix: same id, different operation → refuse, never
    -- replay another op's result. Legacy rows have no fingerprint;
    -- entity/entity_id still scope them.
    -- 085 (SEC Low): a stored result replays ONLY to the user who
    -- applied it. Any tenant member who learned an operation_id
    -- (+ exact payload) previously received another user's result.
    -- Legacy rows (applied_by NULL, pre-085) still replay on exact
    -- fingerprint and are bound to the first replayer below.
    IF v_existing.applied_by IS NOT NULL
       AND v_existing.applied_by IS DISTINCT FROM auth.uid() THEN
      RETURN jsonb_build_object(
        'ok', false,
        'reason', 'operation_id_reuse',
        'server_time', now());
    END IF;
    IF v_existing.entity IS DISTINCT FROM p_entity
       OR v_existing.entity_id IS DISTINCT FROM p_entity_id
       OR (v_existing.request_fingerprint IS NOT NULL
           AND v_existing.request_fingerprint <> v_fingerprint) THEN
      RETURN jsonb_build_object(
        'ok', false,
        'reason', 'operation_id_reuse',
        'server_time', now());
    END IF;
    IF v_existing.applied_by IS NULL THEN
      UPDATE public.sync_applied_ops
         SET applied_by = auth.uid()
       WHERE tenant_id = v_tenant AND operation_id = p_operation_id;
    END IF;
    RETURN v_existing.result
      || jsonb_build_object('already_applied', true, 'server_time', now());
  END IF;

  v_result := public.sync_apply(
    p_entity, p_entity_id, p_base_revision, p_payload, p_op);

  BEGIN
    INSERT INTO public.sync_applied_ops
      (operation_id, tenant_id, entity, entity_id, result,
       request_fingerprint, applied_by)
    VALUES
      (p_operation_id, v_tenant, p_entity, p_entity_id, v_result,
       v_fingerprint, auth.uid())
    ON CONFLICT (tenant_id, operation_id) DO NOTHING;
  EXCEPTION WHEN OTHERS THEN
    -- Dedupe bookkeeping must never fail the sync itself.
    NULL;
  END;

  RETURN v_result || jsonb_build_object('server_time', now());
END;
$$;

COMMENT ON FUNCTION
  public.sync_apply_idempotent(TEXT, UUID, INT, JSONB, TEXT, TEXT) IS
  '085 (SEC Low, base 084): stored dedupe result replays only to '
  'applied_by (legacy NULL rows bind to first exact-fingerprint '
  'replayer). Advisory lock, tenant scope, server_time unchanged.';

REVOKE ALL ON FUNCTION
  public.sync_apply_idempotent(TEXT, UUID, INT, JSONB, TEXT, TEXT)
  FROM PUBLIC;
REVOKE ALL ON FUNCTION
  public.sync_apply_idempotent(TEXT, UUID, INT, JSONB, TEXT, TEXT)
  FROM anon;
GRANT EXECUTE ON FUNCTION
  public.sync_apply_idempotent(TEXT, UUID, INT, JSONB, TEXT, TEXT)
  TO authenticated, service_role;

-- ── 4. Capacity guards: lock parent row, then count ─────────────
-- Two concurrent allocations both counted "one bed left" and both
-- inserted. SELECT ... FOR UPDATE on the room/route row
-- serialises allocations per room/route; the count then sees the
-- winner's committed row. Lock order is always parent-row first,
-- so no deadlock cycle is introduced.
CREATE OR REPLACE FUNCTION public.hostel_capacity_guard()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_capacity INT;
  v_active   INT;
BEGIN
  IF NEW.vacated_on IS NOT NULL THEN
    RETURN NEW;
  END IF;
  SELECT capacity INTO v_capacity
    FROM public.hostel_rooms
   WHERE id = NEW.room_id AND tenant_id = NEW.tenant_id
     FOR UPDATE;
  IF v_capacity IS NULL THEN
    RETURN NEW; -- FK will reject
  END IF;
  SELECT count(*) INTO v_active
    FROM public.hostel_allocations
   WHERE room_id = NEW.room_id
     AND tenant_id = NEW.tenant_id
     AND vacated_on IS NULL
     AND id <> NEW.id;
  IF v_active >= v_capacity THEN
    RAISE EXCEPTION 'hostel room is full (capacity %)', v_capacity
      USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.transport_capacity_guard()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_capacity INT;
  v_active   INT;
BEGIN
  IF NOT NEW.is_active THEN
    RETURN NEW;
  END IF;
  SELECT capacity INTO v_capacity
    FROM public.transport_routes
   WHERE id = NEW.route_id AND tenant_id = NEW.tenant_id
     FOR UPDATE;
  IF v_capacity IS NULL OR v_capacity = 0 THEN
    RETURN NEW; -- FK rejects unknown route; 0 = capacity unset
  END IF;
  SELECT count(*) INTO v_active
    FROM public.transport_students
   WHERE route_id = NEW.route_id
     AND tenant_id = NEW.tenant_id
     AND is_active
     AND id <> NEW.id;
  IF v_active >= v_capacity THEN
    RAISE EXCEPTION 'transport route is full (capacity %)', v_capacity
      USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END;
$$;

-- ── 5a. Input bounds: amount caps + real months (NOT VALID) ─────
-- Guarded per column (042 pattern): a legacy table missing the
-- column is skipped with a WARNING, never a failed migration.
-- Cap = 1,000,000,000 rupees (100 crore), mirroring the client
-- kMaxAmountRupees. NOT VALID: new bad data is blocked at once;
-- dirty legacy rows are reported by VALIDATE, not deleted here.
DO $$
DECLARE
  spec RECORD;
BEGIN
  FOR spec IN SELECT * FROM (VALUES
    ('fees', 'amount_due'), ('fees', 'amount_paid'),
    ('payments', 'amount'), ('income', 'amount'),
    ('expenses', 'amount'), ('transactions', 'amount'),
    ('invoices', 'total'),
    ('canteen_items', 'price'), ('canteen_sales', 'amount'),
    ('canteen_sales', 'unit_price'),
    ('transport_routes', 'monthly_fee'),
    ('transport_fee_charges', 'amount'),
    ('salary_payments', 'gross_amount')
  ) AS v(tbl, col)
  LOOP
    IF EXISTS (SELECT 1 FROM information_schema.columns
                WHERE table_schema = 'public'
                  AND table_name = spec.tbl
                  AND column_name = spec.col) THEN
      IF NOT EXISTS (SELECT 1 FROM pg_constraint
                      WHERE conname = 'chk_' || spec.tbl || '_' ||
                            spec.col || '_cap085') THEN
        EXECUTE format(
          'ALTER TABLE public.%I ADD CONSTRAINT %I '
          'CHECK (%I <= 1000000000) NOT VALID',
          spec.tbl, 'chk_' || spec.tbl || '_' || spec.col || '_cap085',
          spec.col);
      END IF;
    ELSE
      RAISE WARNING '085: %.% not found — amount cap skipped',
        spec.tbl, spec.col;
    END IF;
  END LOOP;

  -- Real calendar months: '2026-13' must never be a fee month.
  FOR spec IN SELECT * FROM (VALUES
    ('fees', 'month', false),
    ('transport_fee_charges', 'month', false),
    ('invoices', 'billing_month', true)
  ) AS v(tbl, col, nullable)
  LOOP
    IF EXISTS (SELECT 1 FROM information_schema.columns
                WHERE table_schema = 'public'
                  AND table_name = spec.tbl
                  AND column_name = spec.col) THEN
      IF NOT EXISTS (SELECT 1 FROM pg_constraint
                      WHERE conname = 'chk_' || spec.tbl || '_' ||
                            spec.col || '_month085') THEN
        EXECUTE format(
          'ALTER TABLE public.%I ADD CONSTRAINT %I CHECK (%s) NOT VALID',
          spec.tbl, 'chk_' || spec.tbl || '_' || spec.col || '_month085',
          CASE WHEN spec.nullable
               THEN format('%I IS NULL OR %I ~ %L', spec.col, spec.col,
                           '^[0-9]{4}-(0[1-9]|1[0-2])$')
               ELSE format('%I ~ %L', spec.col,
                           '^[0-9]{4}-(0[1-9]|1[0-2])$')
          END);
      END IF;
    ELSE
      RAISE WARNING '085: %.% not found — month check skipped',
        spec.tbl, spec.col;
    END IF;
  END LOOP;

  -- Quantity sanity (stock/qty/capacity typo bounds).
  FOR spec IN SELECT * FROM (VALUES
    ('canteen_sales', 'qty', 100000),
    ('canteen_items', 'stock', 10000000),
    ('hostel_rooms', 'capacity', 10000),
    ('transport_routes', 'capacity', 10000)
  ) AS v(tbl, col, cap)
  LOOP
    IF EXISTS (SELECT 1 FROM information_schema.columns
                WHERE table_schema = 'public'
                  AND table_name = spec.tbl
                  AND column_name = spec.col) THEN
      IF NOT EXISTS (SELECT 1 FROM pg_constraint
                      WHERE conname = 'chk_' || spec.tbl || '_' ||
                            spec.col || '_cap085') THEN
        EXECUTE format(
          'ALTER TABLE public.%I ADD CONSTRAINT %I '
          'CHECK (%I <= %s) NOT VALID',
          spec.tbl, 'chk_' || spec.tbl || '_' || spec.col || '_cap085',
          spec.col, spec.cap);
      END IF;
    END IF;
  END LOOP;
END $$;

-- ── 5b. Future-date guard triggers ──────────────────────────────
-- Records of things that already happened (attendance, payments,
-- income, expenses, sales, salary) may not be future-dated.
-- One day of slack absorbs timezone/clock differences. UPDATEs
-- that do not change the date are never blocked (legacy rows).
-- TG_ARGV: (column, max_future_days, max_backdate_days or -1).
CREATE OR REPLACE FUNCTION public.input_date_bounds_guard()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_col    TEXT := TG_ARGV[0];
  v_future INT  := TG_ARGV[1]::INT;
  v_back   INT  := TG_ARGV[2]::INT;
  v_new    DATE;
  v_old    DATE;
BEGIN
  v_new := NULLIF(to_jsonb(NEW) ->> v_col, '')::DATE;
  IF v_new IS NULL THEN
    RETURN NEW;
  END IF;
  IF TG_OP = 'UPDATE' THEN
    v_old := NULLIF(to_jsonb(OLD) ->> v_col, '')::DATE;
    IF v_old IS NOT DISTINCT FROM v_new THEN
      RETURN NEW;
    END IF;
  END IF;
  IF v_new > CURRENT_DATE + v_future THEN
    RAISE EXCEPTION 'date % is in the future (%)', v_new, v_col
      USING ERRCODE = '23514';
  END IF;
  IF v_back >= 0 AND v_new < CURRENT_DATE - v_back THEN
    RAISE EXCEPTION 'date % is backdated beyond % days (%)',
      v_new, v_back, v_col USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END;
$$;

DO $$
DECLARE
  spec RECORD;
BEGIN
  FOR spec IN SELECT * FROM (VALUES
    ('attendance', 'date', 1, -1),
    ('payments', 'payment_date', 1, -1),
    ('income', 'received_date', 1, -1),
    ('expenses', 'expense_date', 1, -1),
    ('transactions', 'entry_date', 1, -1),
    ('canteen_sales', 'sold_on', 1, -1),
    ('salary_payments', 'paid_on', 1, -1),
    ('certificate_issuances', 'issued_on', 0, 730)
  ) AS v(tbl, col, future_days, back_days)
  LOOP
    IF EXISTS (SELECT 1 FROM information_schema.columns
                WHERE table_schema = 'public'
                  AND table_name = spec.tbl
                  AND column_name = spec.col) THEN
      EXECUTE format('DROP TRIGGER IF EXISTS %I ON public.%I',
                     'trg_' || spec.tbl || '_date_bounds085', spec.tbl);
      EXECUTE format(
        'CREATE TRIGGER %I BEFORE INSERT OR UPDATE ON public.%I '
        'FOR EACH ROW EXECUTE FUNCTION '
        'public.input_date_bounds_guard(%L, %L, %L)',
        'trg_' || spec.tbl || '_date_bounds085', spec.tbl,
        spec.col, spec.future_days::TEXT, spec.back_days::TEXT);
    ELSE
      RAISE WARNING '085: %.% not found — date guard skipped',
        spec.tbl, spec.col;
    END IF;
  END LOOP;
END $$;

-- ── 5c. certificate_mint: issue-date bounds (083 body + guard) ──
CREATE OR REPLACE FUNCTION public.certificate_mint(
  p_tenant_id UUID,
  p_student_id UUID,
  p_cert_type TEXT,
  p_issued_on DATE DEFAULT CURRENT_DATE
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_name TEXT;
  v_serial TEXT;
  v_id UUID;
  v_issued DATE := COALESCE(p_issued_on, CURRENT_DATE);
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '42501';
  END IF;
  IF p_cert_type NOT IN ('character', 'transfer') THEN
    RAISE EXCEPTION 'invalid certificate type' USING ERRCODE = '22023';
  END IF;
  -- 085 (SEC Low): a serial minted today must not pose as issued
  -- in a past year (serial year derives from issued_on) or in
  -- the future. Two years of backdating covers genuine late
  -- issuance; the 5b trigger backstops direct inserts.
  IF v_issued > CURRENT_DATE OR v_issued < CURRENT_DATE - 730 THEN
    RAISE EXCEPTION 'issued_on out of bounds' USING ERRCODE = '22023';
  END IF;
  IF NOT public.is_platform_admin()
     AND NOT (public.is_tenant_member(p_tenant_id)
              AND public.tenant_has_permission(
                    p_tenant_id, 'certificates.issue')) THEN
    RAISE EXCEPTION 'certificates.issue permission required'
      USING ERRCODE = '42501';
  END IF;

  SELECT name INTO v_name
  FROM public.students
  WHERE id = p_student_id AND tenant_id = p_tenant_id;
  IF v_name IS NULL THEN
    RAISE EXCEPTION 'student not found in tenant' USING ERRCODE = 'P0002';
  END IF;

  v_serial := 'M360-' || to_char(v_issued, 'YYYY')
    || '-' || lpad(nextval('public.certificate_serial_seq')::text, 6, '0')
    || '-' || upper(substr(md5(gen_random_uuid()::text), 1, 10));

  INSERT INTO public.certificate_issuances
    (tenant_id, student_id, cert_type, serial, student_name,
     issued_on, issued_by)
  VALUES
    (p_tenant_id, p_student_id, p_cert_type, v_serial, v_name,
     v_issued, auth.uid())
  RETURNING id INTO v_id;

  RETURN jsonb_build_object(
    'id', v_id, 'serial', v_serial, 'student_name', v_name,
    'cert_type', p_cert_type,
    'issued_on', v_issued);
END;
$$;

REVOKE ALL ON FUNCTION public.certificate_mint(UUID, UUID, TEXT, DATE)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.certificate_mint(UUID, UUID, TEXT, DATE)
  TO authenticated;

-- ── 6. custom_values jsonb shape/size ───────────────────────────
DO $$
DECLARE
  spec RECORD;
BEGIN
  FOR spec IN SELECT * FROM (VALUES ('students'), ('staff')) AS v(tbl)
  LOOP
    IF EXISTS (SELECT 1 FROM information_schema.columns
                WHERE table_schema = 'public'
                  AND table_name = spec.tbl
                  AND column_name = 'custom_values') THEN
      IF NOT EXISTS (SELECT 1 FROM pg_constraint
                      WHERE conname = 'chk_' || spec.tbl ||
                            '_custom_values085') THEN
        EXECUTE format(
          'ALTER TABLE public.%I ADD CONSTRAINT %I CHECK ('
          'jsonb_typeof(custom_values) = ''object'' '
          'AND pg_column_size(custom_values) <= 16384) NOT VALID',
          spec.tbl, 'chk_' || spec.tbl || '_custom_values085');
      END IF;
    ELSE
      RAISE WARNING '085: %.custom_values not found — check skipped',
        spec.tbl;
    END IF;
  END LOOP;
END $$;

-- ── 7. documents bucket orphan (repeat of 084 §5, loud) ─────────
DO $$
DECLARE
  v_objects INT;
BEGIN
  IF to_regclass('storage.buckets') IS NULL THEN
    RETURN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM storage.buckets WHERE id = 'documents') THEN
    RETURN; -- already cleaned up
  END IF;
  SELECT COUNT(*) INTO v_objects
    FROM storage.objects WHERE bucket_id = 'documents';
  RAISE WARNING '085: storage bucket ''documents'' still exists '
    'with % object(s). It is default-deny (no policies) but '
    'orphaned. Objects are user data: inspect and remove via the '
    'Storage API/dashboard, then delete the bucket there. '
    'NOT deleted by this migration.', v_objects;
END $$;

INSERT INTO public.schema_migrations(version)
VALUES ('085_wave_d_lows')
ON CONFLICT DO NOTHING;

COMMIT;
