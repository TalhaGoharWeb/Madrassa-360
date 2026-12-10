-- ═══════════════════════════════════════════════════════════════════
-- 057_student_roll_no_sequence.sql — Wave 3 (W3C, students server-side)
-- Audit remediation, 2026-12-10. Apply in numeric order; assumes 052
-- (ux_students_roll_no + ux_students_identity) and 054 (NULL-safe
-- identity index + is_active trigger) are already applied. Do NOT edit
-- 052/054 — every fix below ships here.
--
-- Fixes (REG IDs from MASTER_ISSUE_REGISTRY.md):
--
--   REG-P2-036 — Roll-number max+1 races across devices.
--     The client minted roll numbers as local MAX(roll_no)+1, so two
--     devices admitting at once minted the same number; the loser
--     only found out when sync_apply's INSERT raised 23505 — which
--     the transport swallowed as a transport failure (null → backoff
--     → 5 retries → dead_letter), never a visible conflict.
--     Fix (server-side sequence, 048 receipt_sequences pattern):
--       (a) student_roll_sequences: one row-locked counter per tenant.
--       (b) mint_student_roll_no(p_tenant_id): atomically returns the
--           next number as TEXT. The FIRST mint for a tenant seeds
--           from MAX(live numeric roll_no) so legacy numbers are
--           never re-minted; later mints increment under a row lock,
--           so concurrent mints serialise and can never collide.
--       (c) trg_students_assign_roll_no: BEFORE INSERT trigger — a
--           blank roll_no (NULL or '') means "assign me one" and is
--           replaced by the minted number. An EXPLICIT number is kept
--           verbatim: if it is taken, the 052 unique index raises and
--           sync_apply (§5) turns it into a visible conflict instead
--           of a silent retry.
--     Client contract (student_repository.dart, same wave): the
--     locally minted number is PROVISIONAL (display/sort only); a
--     queued CREATE carries roll_no '' so the server mints the
--     authoritative number, which overwrites the provisional one on
--     pull. DEPLOYMENT ORDER: apply 057 live BEFORE shipping the
--     client build that blanks the queued roll_no — against a
--     pre-057 server a blank roll_no would land as '' (052's index
--     excludes blanks, so nothing breaks, but the student would show
--     no number until 057 lands and the row is re-synced).
--
--   REG-P2-054 — Student duplicate guard is local-only; cross-device
--     duplicates become invisible conflicts.
--     The local guard (repository, same transaction as the insert)
--     cannot see another device's admission. The 052/054 unique
--     index ux_students_identity IS the server backstop — but a
--     violation raised out of sync_apply as a PostgREST exception,
--     which SupabaseSyncTransport.applyOp maps to null (transport
--     failure): the op burned retries forever and never reached the
--     conflict-review UI. Fix:
--       (d) sync_apply (§5 — 033 body verbatim + two wrapped
--           EXECUTEs) catches unique_violation on students and
--           RETURNS a structured conflict instead of raising:
--             {ok:false, reason:'conflict',
--              conflict_kind:'duplicate_student' | 'roll_no_taken' |
--                             'unique_violation',
--              detail:'<human-readable, incl. the conflicting name /
--                      roll number>',
--              server_row:<the live row holding the key>,
--              server_revision:<its revision>, financial:false}
--           'conflict' is already in the engine's _conflictReasons,
--           so the op is parked in sync_conflicts for explicit review
--           (visible, with the local-vs-server comparison) instead of
--           retrying silently. conflict_kind/detail ride along for the
--           review UI to label precisely (Wave 3 W3B: add Urdu labels
--           for the two kinds in conflict_review_screen.dart
--           _reasonText; the engine stores the RPC reason as
--           'server_newer'/'conflict_after_rebase', so the kind must
--           be read from the parked row's server payload / a future
--           _conflict_kind meta — see the 057 section of the W3C
--           report).
--           The helper (e) always returns a non-null server_row: a
--           null row would make the engine fetch by the never-landed
--           new id, conclude "absent" and silently DROP the local
--           admission. The lookup must find the row (the index fired
--           because it exists); the payload-derived fallback covers
--           only the vanishing race where it was deleted between the
--           failed write and the lookup — and then the retry succeeds,
--           because the key is free again.
--       (f) The same handling wraps the UPDATE branch: renaming a
--           student onto a taken roll_no / identity is the same
--           invisible-retry bug. The lookup merges the payload over
--           the existing row (v_row || p_payload).
--     What is NOT changed: the local DuplicateStudentException guard
--     stays as the first line of defence (instant Urdu feedback at
--     admission time); the server index + this mapping are the
--     cross-device backstop. No sync_engine.dart or UI change is in
--     this migration — the 'conflict' reason routes through the
--     existing, unmodified engine path.
--
-- Idempotent: CREATE TABLE IF NOT EXISTS / CREATE OR REPLACE /
-- IF NOT EXISTS / ON CONFLICT DO NOTHING throughout.
-- ═══════════════════════════════════════════════════════════════════

-- ── (a) student_roll_sequences (tenant-scoped counter) ──────────
-- Mirrors 048 receipt_sequences: only SECURITY DEFINER functions
-- touch this table; RLS default-deny, no policies.
CREATE TABLE IF NOT EXISTS public.student_roll_sequences (
  tenant_id   UUID        PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  last_number BIGINT      NOT NULL DEFAULT 0 CHECK (last_number >= 0),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
COMMENT ON TABLE public.student_roll_sequences IS
  '057 (REG-P2-036): tenant-scoped roll-number counter. Bumped only '
  'inside mint_student_roll_no (row-locked). last_number = 0 means '
  '"never minted": the first mint seeds from MAX(live numeric roll_no).';

ALTER TABLE public.student_roll_sequences ENABLE ROW LEVEL SECURITY;
-- (No policies: default-deny for anon/authenticated; definer bypasses RLS.)

-- ── (b) mint_student_roll_no ─────────────────────────────────────
CREATE OR REPLACE FUNCTION public.mint_student_roll_no(p_tenant_id UUID)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_n    BIGINT;
  v_seed BIGINT;
BEGIN
  -- Claim the tenant's counter row (creates it at 0 on first mint).
  INSERT INTO public.student_roll_sequences (tenant_id, last_number)
  VALUES (p_tenant_id, 0)
  ON CONFLICT (tenant_id) DO NOTHING;

  -- Row-lock: concurrent mints serialise here — two devices can never
  -- mint the same number.
  SELECT last_number INTO v_n
    FROM public.student_roll_sequences
   WHERE tenant_id = p_tenant_id
     FOR UPDATE;

  IF v_n = 0 THEN
    -- First mint for this tenant: seed from the highest live numeric
    -- roll number already on file, so legacy numbers are never
    -- re-minted. Only short digit strings count (legacy values can be
    -- arbitrary text); the 9-digit cap keeps the cast inside BIGINT.
    SELECT COALESCE(MAX(btrim(roll_no)::BIGINT), 0) INTO v_seed
      FROM public.students
     WHERE tenant_id = p_tenant_id
       AND deleted_at IS NULL
       AND btrim(roll_no) ~ '^[0-9]{1,9}$';
    v_n := v_seed + 1;
  ELSE
    v_n := v_n + 1;
  END IF;

  UPDATE public.student_roll_sequences
     SET last_number = v_n, updated_at = now()
   WHERE tenant_id = p_tenant_id;

  RETURN v_n::TEXT;
END;
$$;
COMMENT ON FUNCTION public.mint_student_roll_no(UUID) IS
  '057 (REG-P2-036): mints the next tenant-scoped student roll number. '
  'Atomic via the row-locked upsert; the first mint seeds from MAX(live '
  'numeric roll_no) so legacy numbers are never re-minted.';

REVOKE ALL ON FUNCTION public.mint_student_roll_no(UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.mint_student_roll_no(UUID) FROM anon;
-- authenticated gets no direct grant either: only the trigger calls
-- it, and the trigger function is SECURITY DEFINER (same pattern as
-- 048 mint_fee_receipt).

-- ── (c) BEFORE INSERT trigger: blank roll_no → mint ─────────────
CREATE OR REPLACE FUNCTION public.trg_students_assign_roll_no()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  -- Blank roll_no means "assign me one" (offline client queue or a
  -- direct insert without a number). The server sequence is the only
  -- minting authority. An explicit number is kept verbatim: if it is
  -- taken, the 052 unique index raises and sync_apply (§5) turns it
  -- into a visible conflict instead of a silent retry.
  IF NEW.roll_no IS NULL OR btrim(NEW.roll_no) = '' THEN
    NEW.roll_no := public.mint_student_roll_no(NEW.tenant_id);
  END IF;
  RETURN NEW;
END;
$$;
COMMENT ON FUNCTION public.trg_students_assign_roll_no() IS
  '057 (REG-P2-036): BEFORE INSERT trigger minting a roll number from '
  'the tenant sequence when NEW.roll_no is blank. Explicit numbers are '
  'kept verbatim (taken ones surface via sync_apply as roll_no_taken).';

DROP TRIGGER IF EXISTS trg_students_assign_roll_no ON public.students;
CREATE TRIGGER trg_students_assign_roll_no
  BEFORE INSERT ON public.students
  FOR EACH ROW EXECUTE FUNCTION public.trg_students_assign_roll_no();

REVOKE ALL ON FUNCTION public.trg_students_assign_roll_no() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.trg_students_assign_roll_no() FROM anon;

-- ── (e) unique-violation → structured conflict helper ───────────
-- Called ONLY from sync_apply's INSERT/UPDATE exception handlers
-- (§5). Maps the violated 052 index to the conflicting live row and
-- returns the conflict payload the engine parks for review.
CREATE OR REPLACE FUNCTION public.student_unique_violation_conflict(
  p_tenant     UUID,
  p_payload    JSONB,
  p_constraint TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_row      JSONB;
  v_revision INT;
  v_kind     TEXT;
  v_detail   TEXT;
  v_roll_no  TEXT := NULLIF(btrim(COALESCE(p_payload->>'roll_no', '')), '');
  v_name     TEXT := lower(btrim(COALESCE(p_payload->>'name', '')));
  v_father   TEXT := lower(btrim(COALESCE(p_payload->>'father_name', '')));
  v_class    UUID;
BEGIN
  BEGIN
    v_class := NULLIF(p_payload->>'class_id', '')::UUID;
  EXCEPTION WHEN OTHERS THEN
    v_class := NULL;
  END;

  IF p_constraint = 'ux_students_roll_no' THEN
    v_kind := 'roll_no_taken';
    SELECT to_jsonb(s), s.revision INTO v_row, v_revision
      FROM public.students s
     WHERE s.tenant_id = p_tenant
       AND s.roll_no = v_roll_no
       AND s.deleted_at IS NULL
     LIMIT 1;
    v_detail := 'Roll number ' || COALESCE(v_roll_no, '?') ||
      ' is already taken in this tenant' ||
      CASE WHEN v_row IS NOT NULL THEN ' by ' || (v_row->>'name') ELSE '' END;
  ELSIF p_constraint = 'ux_students_identity' THEN
    v_kind := 'duplicate_student';
    SELECT to_jsonb(s), s.revision INTO v_row, v_revision
      FROM public.students s
     WHERE s.tenant_id = p_tenant
       AND lower(btrim(COALESCE(s.name, ''))) = v_name
       AND lower(btrim(COALESCE(s.father_name, ''))) = v_father
       AND s.class_id IS NOT DISTINCT FROM v_class
       AND s.deleted_at IS NULL
     LIMIT 1;
    v_detail := 'A live student with this name, father name and class already exists' ||
      CASE WHEN v_row IS NOT NULL THEN ' (roll no ' || COALESCE(v_row->>'roll_no', '?') || ')' ELSE '' END;
  ELSE
    -- Unknown student unique index: still surface it as a visible
    -- conflict rather than an invisible transport retry.
    v_kind := 'unique_violation';
    v_detail := 'Student conflicts with an existing record (constraint ' ||
      COALESCE(p_constraint, '?') || ')';
  END IF;

  -- The engine parks a conflict ONLY when server_row is present: a
  -- null server_row makes it fetch by the (never-landed) new id,
  -- conclude "absent" and silently DROP the local admission. The
  -- lookup above must find the row (the index fired because it
  -- exists); this fallback covers only the vanishing race where it
  -- was deleted between the failed write and the lookup — and then
  -- the retry succeeds, because the key is free again.
  IF v_row IS NULL THEN
    v_row := jsonb_build_object(
      'id',         p_payload->>'id',
      'tenant_id',  p_tenant::TEXT,
      'name',       p_payload->>'name',
      'father_name', p_payload->>'father_name',
      'class_id',   p_payload->>'class_id',
      'roll_no',    p_payload->>'roll_no',
      'updated_at', COALESCE(p_payload->>'updated_at',
                             to_char(now() AT TIME ZONE 'UTC',
                                     'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')));
    v_revision := 0;
  END IF;

  RETURN jsonb_build_object(
    'ok', false,
    'reason', 'conflict',
    'conflict_kind', v_kind,
    'detail', v_detail,
    'server_row', v_row,
    'server_revision', COALESCE(v_revision, 0),
    'financial', false
  );
END;
$$;
COMMENT ON FUNCTION
  public.student_unique_violation_conflict(UUID, JSONB, TEXT) IS
  '057 (REG-P2-054): maps a students unique_violation (052 indexes) to '
  'the structured conflict payload sync_apply returns instead of '
  'raising, so the engine parks it for review. reason is ''conflict'' '
  '(already in the engine''s _conflictReasons); conflict_kind '
  'distinguishes duplicate_student / roll_no_taken / unique_violation. '
  'server_row is never null (see body) so the engine never mistakes '
  'the conflict for a deleted row.';

REVOKE ALL ON FUNCTION
  public.student_unique_violation_conflict(UUID, JSONB, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION
  public.student_unique_violation_conflict(UUID, JSONB, TEXT) FROM anon;
-- No authenticated grant: only sync_apply (SECURITY DEFINER) calls it.

-- ── §5 below: sync_apply (033 body verbatim + unique_violation ───
-- ── handling on the INSERT and UPDATE writes) ────────────────────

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
      RETURN jsonb_build_object('ok', false, 'reason', 'already_exists',
                                'server_revision', v_cur_revision,
                                'server_row', v_row,
                                'financial', v_financial);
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
    BEGIN
      v_class_id := NULLIF(v_row->>'class_id','')::UUID;
    EXCEPTION WHEN OTHERS THEN
      v_class_id := NULL;
    END;
    IF v_class_id IS NULL THEN
      BEGIN
        v_class_id := NULLIF(p_payload->>'class_id','')::UUID;
      EXCEPTION WHEN OTHERS THEN
        v_class_id := NULL;
      END;
    END IF;
    IF NOT public.sync_scope_ok(v_tenant, v_perm, v_class_id) THEN
      RETURN jsonb_build_object('ok', false, 'reason', 'forbidden:scope');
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
  '057 (base 033): 033 + correctness (membership check before the '
  'existence probe, server_row scoped to the caller''s tenant, '
  'not_found instead of a membership exception, atomic '
  'revision-predicated UPDATE/soft-DELETE) + students unique_violation '
  'surfacing: a students INSERT/UPDATE that violates the 052 indexes '
  'returns {ok:false, reason:''conflict'', conflict_kind: '
  'duplicate_student | roll_no_taken | unique_violation, server_row} '
  'via student_unique_violation_conflict instead of raising, so the '
  'engine parks it for review rather than retrying it invisibly '
  '(REG-P2-054).';


-- ── 057: lock down sync_apply execute (054 grants re-stated; ──────
-- ── CREATE OR REPLACE preserves grants, this just pins them) ──────
REVOKE ALL ON FUNCTION
  public.sync_apply(TEXT, UUID, INT, JSONB, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION
  public.sync_apply(TEXT, UUID, INT, JSONB, TEXT) FROM anon;
GRANT EXECUTE ON FUNCTION
  public.sync_apply(TEXT, UUID, INT, JSONB, TEXT) TO authenticated, service_role;

-- ── ledger ───────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version) VALUES ('057_student_roll_no_sequence')
ON CONFLICT DO NOTHING;
