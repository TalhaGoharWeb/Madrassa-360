-- ═══════════════════════════════════════════════════════════════════
-- 090_sweep_fixes.sql — post-phone-check sweep (14 Dec 2026).
-- Idempotent; safe to re-run. Staging first, then prod.
--
-- 1. attendance status CHECK gains 'late': the client has always
--    offered «تاخیر» (late) but the live CHECK allows only
--    present/absent/leave, so every late mark failed 23514 in
--    sync and dead-lettered. (082 aggregates already count 'late'.)
-- 2. updated_at on attendance/classes/exams/results/announcements/
--    darja_sections/book_issues: absent live, so serverUpdatedAt
--    was always null — attendance deterministic merge and normal
--    LWW always parked instead of resolving. Column + existing
--    set_updated_at() trigger; existing rows get now() (one
--    re-pull wave via server_version backfill below is NOT forced
--    for these — updated_at only matters on future writes).
-- 3. server_version NULL backfill on sync tables: pre-016 rows
--    with NULL are invisible to pull (gt watermark). Live sampled
--    counts were 0; this is a safe no-op there and heals any
--    tenant/table that still has them.
-- 4. sync_apply: 085 body verbatim + 'fees'/'finance_transactions'
--    in v_financial (see inline note). Client financialEntities
--    updated in the same commit.
-- ═══════════════════════════════════════════════════════════════════

BEGIN;

-- ── 1. attendance 'late' ─────────────────────────────────────────
ALTER TABLE public.attendance
  DROP CONSTRAINT IF EXISTS attendance_status_check;
ALTER TABLE public.attendance
  ADD CONSTRAINT attendance_status_check
  CHECK (status = ANY (ARRAY['present','absent','leave','late']));

-- ── 2. updated_at where missing ──────────────────────────────────
DO $$
DECLARE
  t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['attendance','classes','exams','results',
                           'announcements','darja_sections',
                           'book_issues']
  LOOP
    EXECUTE format(
      'ALTER TABLE public.%I ADD COLUMN IF NOT EXISTS '
      'updated_at TIMESTAMPTZ NOT NULL DEFAULT now()', t);
    EXECUTE format('DROP TRIGGER IF EXISTS %I ON public.%I',
                   t || '_set_updated_at', t);
    EXECUTE format(
      'CREATE TRIGGER %I BEFORE UPDATE ON public.%I '
      'FOR EACH ROW EXECUTE FUNCTION public.set_updated_at()',
      t || '_set_updated_at', t);
  END LOOP;
END $$;

-- ── 3. server_version NULL backfill (sync tables) ────────────────
DO $$
DECLARE
  t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['darjas','classes','students','staff',
    'attendance','fees','exams','results','announcements',
    'darja_sections','library_books','book_issues','accounts',
    'invoices','invoice_items','payments','expenses','income',
    'transactions']
  LOOP
    IF EXISTS (SELECT 1 FROM information_schema.columns
                WHERE table_schema='public' AND table_name=t
                  AND column_name='server_version') THEN
      EXECUTE format(
        'UPDATE public.%I SET server_version = '
        'nextval(''public.sync_server_version_seq'') '
        'WHERE server_version IS NULL', t);
    END IF;
  END LOOP;
END $$;

-- ── 4. sync_apply with fees financial ────────────────────────────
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

  -- 090: 'fees' + 'finance_transactions' are financial too
  -- (docs/OFFLINE_SYNC.md always claimed fees never auto-overwrite;
  -- the set omitted them, so a stale full-row fee payload could
  -- rebase over a newer server collection).
  v_financial := v_entity IN (
    'accounts','fee_structures','fee_items','invoices','invoice_items',
    'payments','payment_allocations','refunds','discounts','scholarships',
    'expenses','income','transactions','fees','finance_transactions'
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

REVOKE ALL ON FUNCTION
  public.sync_apply(TEXT, UUID, INT, JSONB, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION
  public.sync_apply(TEXT, UUID, INT, JSONB, TEXT) FROM anon;
GRANT EXECUTE ON FUNCTION
  public.sync_apply(TEXT, UUID, INT, JSONB, TEXT)
  TO authenticated, service_role;

INSERT INTO public.schema_migrations(version)
VALUES ('090_sweep_fixes')
ON CONFLICT (version) DO NOTHING;

COMMIT;
