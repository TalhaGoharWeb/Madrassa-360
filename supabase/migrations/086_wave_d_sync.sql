-- ═══════════════════════════════════════════════════════════════════
-- 086_wave_d_sync.sql — Wave D: sync/offline Highs H3–H7 + Lows
-- (deep audit 2026-12-13, Area 5). Apply AFTER 084 (085 is another
-- worker's). Idempotent; safe to re-run. 065/066 posture preserved:
-- no oracle function is touched and no new EXECUTE is granted to
-- authenticated beyond the two RPCs below, each of which re-checks
-- membership + permission server-side (070/072/079 pattern).
--
-- 1. SYNC-H3 (FK ordering): sync_apply_idempotent now catches
--    foreign_key_violation from sync_apply and returns
--    {ok:false, reason:'fk_parent_missing'} WITHOUT recording the
--    operation in sync_applied_ops, so the client can defer the
--    dependent (no retry burn) until its queued parent lands and
--    then replay the same operation_id for real. Previously the
--    23503 propagated as a transport error and dependents burned
--    all 5 retries into dead_letter. Client also orders entities
--    parents-first and maps raw 23503 to the same reason, so this
--    is defence in depth, not a flag day.
--
-- 2. SYNC-H4 (partial pull): server_version was stamped only on
--    INSERT (016 trigger) and by sync_apply — direct PostgREST
--    UPDATEs (staff/library/finance modules) never advanced the
--    pull watermark, so other devices never saw those edits and
--    later overwrote them with stale full-row envelopes. A BEFORE
--    UPDATE stamp trigger on every 016 sync table fixes the root
--    cause; the client now pulls staff/library/finance too.
--    NOTE: rows updated BEFORE this migration keep their old
--    server_version; they converge on their next write. A one-time
--    backfill UPDATE would re-stamp everything and force a full
--    re-pull on every device — deliberately not done here.
--
-- 3. SYNC-H6 (direct-module idempotency):
--    * certificate_mint gains p_idempotency_key (unique per tenant);
--      a timeout retry returns the ORIGINAL serial.
--    * fee_installment_plan_create creates plan + schedule in ONE
--      transaction with an idempotency key (the client's two-step
--      insert could orphan an active plan or cancel a good one).
--    * meetings need no schema change: the client now generates
--      the id and upserts on it.
--
-- 4. SYNC-H7 (cloud backup): the `tenant-backups` bucket the client
--    uploads to never existed and had no policies. Created private
--    here with tenant-bound policies gated on settings.update for
--    EVERY operation (a backup file contains plaintext CNICs —
--    member-wide read would be too loose). Client-side, the cloud
--    copy is opt-in per backup and standalone uploads are drained
--    by the sync engine; until this migration is applied an
--    explicit cloud copy fails honestly as `failed`, never
--    silently "queued" forever.
--
-- 5. Lows: backoff jitter + resolved-conflict pruning shipped in
--    Wave C (client); the 040 bucket-delete no-op is handled in
--    084 §5. Ledger stamp gaps (025–028/050 missing, no 051) are
--    HISTORICAL: applied migrations are not rewritten and this
--    file does not backfill stamps for migrations it cannot prove
--    ran — the gap is documented here so nobody "fixes" the ledger
--    by guessing. This file stamps itself below.
-- ═══════════════════════════════════════════════════════════════════

BEGIN;

-- ── 2. server_version stamp on UPDATE (SYNC-H4) ─────────────────
CREATE OR REPLACE FUNCTION public.sync_stamp_update()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  NEW.server_version := nextval('public.sync_server_version_seq');
  RETURN NEW;
END;
$$;

DO $$
DECLARE
  t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'darjas','classes','students','staff','attendance','fees','exams',
    'results','announcements','darja_sections','library_books',
    'book_issues','finance_transactions','accounts','fee_structures',
    'fee_items','invoices','invoice_items','payments',
    'payment_allocations','refunds','discounts','scholarships',
    'expenses','income','transactions'
  ] LOOP
    -- Guarded: a table (or its server_version column) missing on a
    -- partially-applied chain must warn, not fail the whole file.
    IF to_regclass('public.' || t) IS NULL
       OR NOT EXISTS (SELECT 1 FROM information_schema.columns
                       WHERE table_schema = 'public'
                         AND table_name = t
                         AND column_name = 'server_version') THEN
      RAISE WARNING '086: %.server_version missing — stamp trigger skipped', t;
      CONTINUE;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_trigger
                    WHERE tgname = 'trg_sync_stamp_update'
                      AND tgrelid = ('public.' || t)::regclass) THEN
      EXECUTE format(
        'CREATE TRIGGER trg_sync_stamp_update
           BEFORE UPDATE ON public.%I
           FOR EACH ROW EXECUTE FUNCTION public.sync_stamp_update()', t);
    END IF;
  END LOOP;
END $$;

-- ── 1. sync_apply_idempotent: FK defer outcome (SYNC-H3) ────────
-- Verbatim 084 wrapper + foreign_key_violation handling around the
-- three sync_apply call sites. The FK outcome is NEVER recorded in
-- sync_applied_ops: the operation has not applied and must replay
-- for real once the parent exists.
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
  IF p_operation_id IS NULL OR p_operation_id = '' THEN
    BEGIN
      RETURN public.sync_apply(
        p_entity, p_entity_id, p_base_revision, p_payload, p_op)
        || jsonb_build_object('server_time', now());
    EXCEPTION WHEN foreign_key_violation THEN
      RETURN jsonb_build_object(
        'ok', false, 'reason', 'fk_parent_missing',
        'server_time', now());
    END;
  END IF;

  BEGIN
    v_tenant := NULLIF(p_payload->>'tenant_id', '')::UUID;
  EXCEPTION WHEN OTHERS THEN
    v_tenant := NULL;
  END;

  IF v_tenant IS NULL THEN
    BEGIN
      RETURN public.sync_apply(
        p_entity, p_entity_id, p_base_revision, p_payload, p_op)
        || jsonb_build_object('server_time', now());
    EXCEPTION WHEN foreign_key_violation THEN
      RETURN jsonb_build_object(
        'ok', false, 'reason', 'fk_parent_missing',
        'server_time', now());
    END;
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtext(v_tenant::TEXT), hashtext(p_operation_id));

  v_fingerprint := md5(
    p_entity || '|' || COALESCE(p_entity_id::TEXT, '') || '|' ||
    p_op || '|' || COALESCE(p_base_revision::TEXT, '') || '|' ||
    COALESCE(p_payload::TEXT, ''));

  SELECT result, entity, entity_id, request_fingerprint
    INTO v_existing
    FROM public.sync_applied_ops
   WHERE tenant_id = v_tenant
     AND operation_id = p_operation_id;

  IF FOUND THEN
    IF NOT public.is_tenant_member(v_tenant) THEN
      RAISE EXCEPTION 'sync_apply_idempotent: not an active member of tenant';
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
    RETURN v_existing.result
      || jsonb_build_object('already_applied', true, 'server_time', now());
  END IF;

  BEGIN
    v_result := public.sync_apply(
      p_entity, p_entity_id, p_base_revision, p_payload, p_op);
  EXCEPTION WHEN foreign_key_violation THEN
    -- Parent not on the server yet: deferrable, NOT applied, NOT
    -- recorded — the same operation_id replays after the parent.
    RETURN jsonb_build_object(
      'ok', false, 'reason', 'fk_parent_missing',
      'server_time', now());
  END;

  BEGIN
    INSERT INTO public.sync_applied_ops
      (operation_id, tenant_id, entity, entity_id, result,
       request_fingerprint)
    VALUES
      (p_operation_id, v_tenant, p_entity, p_entity_id, v_result,
       v_fingerprint)
    ON CONFLICT (tenant_id, operation_id) DO NOTHING;
  EXCEPTION WHEN OTHERS THEN
    NULL;
  END;

  RETURN v_result || jsonb_build_object('server_time', now());
END;
$$;

COMMENT ON FUNCTION
  public.sync_apply_idempotent(TEXT, UUID, INT, JSONB, TEXT, TEXT) IS
  '086 (Wave D): 084 advisory-locked, tenant-scoped idempotent '
  'sync_apply wrapper + fk_parent_missing outcome (SYNC-H3): a '
  'foreign-key violation returns a deferrable reason and is never '
  'recorded as applied, so dependents wait for their queued parent '
  'instead of burning retries into dead_letter.';

REVOKE ALL ON FUNCTION
  public.sync_apply_idempotent(TEXT, UUID, INT, JSONB, TEXT, TEXT)
  FROM PUBLIC;
REVOKE ALL ON FUNCTION
  public.sync_apply_idempotent(TEXT, UUID, INT, JSONB, TEXT, TEXT)
  FROM anon;
GRANT EXECUTE ON FUNCTION
  public.sync_apply_idempotent(TEXT, UUID, INT, JSONB, TEXT, TEXT)
  TO authenticated, service_role;

-- ── 3a. certificate_mint idempotency (SYNC-H6) ──────────────────
ALTER TABLE public.certificate_issuances
  ADD COLUMN IF NOT EXISTS idempotency_key UUID;

CREATE UNIQUE INDEX IF NOT EXISTS ux_certificate_issuances_idempotency
  ON public.certificate_issuances (tenant_id, idempotency_key)
  WHERE idempotency_key IS NOT NULL;

-- Drop the 4-arg form so old clients resolve unambiguously to the
-- 5-arg form with its DEFAULT NULL key (083 canteen pattern).
DROP FUNCTION IF EXISTS
  public.certificate_mint(UUID, UUID, TEXT, DATE);

CREATE OR REPLACE FUNCTION public.certificate_mint(
  p_tenant_id UUID,
  p_student_id UUID,
  p_cert_type TEXT,
  p_issued_on DATE DEFAULT CURRENT_DATE,
  p_idempotency_key UUID DEFAULT NULL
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
  v_existing RECORD;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '42501';
  END IF;
  IF p_cert_type NOT IN ('character', 'transfer') THEN
    RAISE EXCEPTION 'invalid certificate type' USING ERRCODE = '22023';
  END IF;
  IF NOT public.is_platform_admin()
     AND NOT (public.is_tenant_member(p_tenant_id)
              AND public.tenant_has_permission(
                    p_tenant_id, 'certificates.issue')) THEN
    RAISE EXCEPTION 'certificates.issue permission required'
      USING ERRCODE = '42501';
  END IF;

  -- Idempotent replay: same key + same mint returns the original
  -- serial; same key + different mint is a client bug, refused.
  IF p_idempotency_key IS NOT NULL THEN
    SELECT id, serial, student_name, cert_type, issued_on,
           student_id
      INTO v_existing
      FROM public.certificate_issuances
     WHERE tenant_id = p_tenant_id
       AND idempotency_key = p_idempotency_key;
    IF FOUND THEN
      IF v_existing.student_id IS DISTINCT FROM p_student_id
         OR v_existing.cert_type IS DISTINCT FROM p_cert_type THEN
        RAISE EXCEPTION
          'certificate_mint: idempotency_key already used for a different certificate'
          USING ERRCODE = '22023';
      END IF;
      RETURN jsonb_build_object(
        'id', v_existing.id, 'serial', v_existing.serial,
        'student_name', v_existing.student_name,
        'cert_type', v_existing.cert_type,
        'issued_on', v_existing.issued_on,
        'duplicate', true);
    END IF;
  END IF;

  SELECT name INTO v_name
  FROM public.students
  WHERE id = p_student_id AND tenant_id = p_tenant_id;
  IF v_name IS NULL THEN
    RAISE EXCEPTION 'student not found in tenant' USING ERRCODE = 'P0002';
  END IF;

  v_serial := 'M360-' || to_char(COALESCE(p_issued_on, CURRENT_DATE), 'YYYY')
    || '-' || lpad(nextval('public.certificate_serial_seq')::text, 6, '0')
    || '-' || upper(substr(md5(random()::text || clock_timestamp()::text), 1, 4));

  BEGIN
    INSERT INTO public.certificate_issuances
      (tenant_id, student_id, cert_type, serial, student_name,
       issued_on, issued_by, idempotency_key)
    VALUES
      (p_tenant_id, p_student_id, p_cert_type, v_serial, v_name,
       COALESCE(p_issued_on, CURRENT_DATE), auth.uid(),
       p_idempotency_key)
    RETURNING id INTO v_id;
  EXCEPTION WHEN unique_violation THEN
    -- Concurrent retry with the same key won the race; return its
    -- serial instead of erroring (our serial sequence value is
    -- simply skipped — gaps are harmless, duplicates are not).
    IF p_idempotency_key IS NULL THEN RAISE; END IF;
    SELECT id, serial, student_name, cert_type, issued_on
      INTO v_existing
      FROM public.certificate_issuances
     WHERE tenant_id = p_tenant_id
       AND idempotency_key = p_idempotency_key;
    IF NOT FOUND THEN RAISE; END IF;
    RETURN jsonb_build_object(
      'id', v_existing.id, 'serial', v_existing.serial,
      'student_name', v_existing.student_name,
      'cert_type', v_existing.cert_type,
      'issued_on', v_existing.issued_on,
      'duplicate', true);
  END;

  RETURN jsonb_build_object(
    'id', v_id, 'serial', v_serial, 'student_name', v_name,
    'cert_type', p_cert_type,
    'issued_on', COALESCE(p_issued_on, CURRENT_DATE),
    'duplicate', false);
END;
$$;

REVOKE ALL ON FUNCTION
  public.certificate_mint(UUID, UUID, TEXT, DATE, UUID)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  public.certificate_mint(UUID, UUID, TEXT, DATE, UUID)
  TO authenticated;

-- ── 3b. installment plan atomic create (SYNC-H6) ────────────────
ALTER TABLE public.fee_installment_plans
  ADD COLUMN IF NOT EXISTS idempotency_key UUID;

CREATE UNIQUE INDEX IF NOT EXISTS ux_fee_installment_plans_idempotency
  ON public.fee_installment_plans (tenant_id, idempotency_key)
  WHERE idempotency_key IS NOT NULL;

CREATE OR REPLACE FUNCTION public.fee_installment_plan_create(
  p_tenant_id UUID,
  p_student_id UUID,
  p_total_paisa BIGINT,
  p_baseline_paid_paisa BIGINT,
  p_schedule JSONB,
  p_note TEXT DEFAULT NULL,
  p_idempotency_key UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_plan_id UUID;
  v_existing RECORD;
  v_count INT;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '42501';
  END IF;
  -- Same gate as the 077 INSERT policies (fees.collect).
  IF NOT public.is_platform_admin()
     AND NOT (public.is_tenant_member(p_tenant_id)
              AND public.tenant_has_permission(
                    p_tenant_id, 'fees.collect')) THEN
    RAISE EXCEPTION 'fees.collect permission required'
      USING ERRCODE = '42501';
  END IF;
  IF p_total_paisa IS NULL OR p_total_paisa <= 0
     OR p_baseline_paid_paisa IS NULL OR p_baseline_paid_paisa < 0
     OR p_schedule IS NULL
     OR jsonb_typeof(p_schedule) <> 'array' THEN
    RAISE EXCEPTION 'fee_installment_plan_create: invalid plan'
      USING ERRCODE = '22023';
  END IF;
  v_count := jsonb_array_length(p_schedule);
  IF v_count < 1 OR v_count > 60 THEN
    RAISE EXCEPTION 'fee_installment_plan_create: schedule must have 1-60 installments'
      USING ERRCODE = '22023';
  END IF;

  IF p_idempotency_key IS NOT NULL THEN
    SELECT id, student_id, status INTO v_existing
      FROM public.fee_installment_plans
     WHERE tenant_id = p_tenant_id
       AND idempotency_key = p_idempotency_key;
    IF FOUND THEN
      IF v_existing.student_id IS DISTINCT FROM p_student_id THEN
        RAISE EXCEPTION
          'fee_installment_plan_create: idempotency_key already used for a different student'
          USING ERRCODE = '22023';
      END IF;
      RETURN jsonb_build_object(
        'plan_id', v_existing.id, 'status', v_existing.status,
        'duplicate', true);
    END IF;
  END IF;

  -- Plan + schedule in ONE transaction: no orphan active plan, no
  -- compensating cancel of a plan whose schedule actually landed.
  -- The one-active-plan partial unique index (077) still applies.
  BEGIN
    INSERT INTO public.fee_installment_plans
      (tenant_id, student_id, total_paisa, baseline_paid_paisa,
       installment_count, note, created_by, idempotency_key)
    VALUES
      (p_tenant_id, p_student_id, p_total_paisa,
       p_baseline_paid_paisa, v_count, p_note, auth.uid(),
       p_idempotency_key)
    RETURNING id INTO v_plan_id;

    INSERT INTO public.fee_installments
      (tenant_id, plan_id, seq, amount_paisa, due_on)
    SELECT p_tenant_id, v_plan_id,
           (item->>'seq')::INT,
           (item->>'amount_paisa')::BIGINT,
           (item->>'due_on')::DATE
      FROM jsonb_array_elements(p_schedule) AS item;
  EXCEPTION WHEN unique_violation THEN
    -- Concurrent retry with the same key: our plan+schedule rolled
    -- back together; return the winner. A unique violation with no
    -- matching key is the one-active-plan index — re-raise honestly.
    IF p_idempotency_key IS NULL THEN RAISE; END IF;
    SELECT id, status INTO v_existing
      FROM public.fee_installment_plans
     WHERE tenant_id = p_tenant_id
       AND idempotency_key = p_idempotency_key;
    IF NOT FOUND THEN RAISE; END IF;
    RETURN jsonb_build_object(
      'plan_id', v_existing.id, 'status', v_existing.status,
      'duplicate', true);
  END;

  RETURN jsonb_build_object(
    'plan_id', v_plan_id, 'status', 'active', 'duplicate', false);
END;
$$;

REVOKE ALL ON FUNCTION public.fee_installment_plan_create(
  UUID, UUID, BIGINT, BIGINT, JSONB, TEXT, UUID)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fee_installment_plan_create(
  UUID, UUID, BIGINT, BIGINT, JSONB, TEXT, UUID)
  TO authenticated;

-- ── 4. tenant-backups bucket + policies (SYNC-H7) ───────────────
INSERT INTO storage.buckets (id, name, public)
VALUES ('tenant-backups', 'tenant-backups', FALSE)
ON CONFLICT (id) DO NOTHING;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_policies
                  WHERE schemaname = 'storage' AND tablename = 'objects'
                    AND policyname = 'tenant_backups_select_tenant') THEN
    CREATE POLICY "tenant_backups_select_tenant"
      ON storage.objects FOR SELECT
      USING (
        bucket_id = 'tenant-backups'
        AND (public.is_platform_admin()
             OR (public.is_tenant_member(
                   public.storage_path_tenant(name))
                 AND public.tenant_has_permission(
                   public.storage_path_tenant(name),
                   'settings.update')))
      );
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies
                  WHERE schemaname = 'storage' AND tablename = 'objects'
                    AND policyname = 'tenant_backups_insert_tenant') THEN
    CREATE POLICY "tenant_backups_insert_tenant"
      ON storage.objects FOR INSERT
      WITH CHECK (
        bucket_id = 'tenant-backups'
        AND (public.is_platform_admin()
             OR (public.is_tenant_member(
                   public.storage_path_tenant(name))
                 AND public.tenant_has_permission(
                   public.storage_path_tenant(name),
                   'settings.update')))
      );
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies
                  WHERE schemaname = 'storage' AND tablename = 'objects'
                    AND policyname = 'tenant_backups_update_tenant') THEN
    CREATE POLICY "tenant_backups_update_tenant"
      ON storage.objects FOR UPDATE
      USING (
        bucket_id = 'tenant-backups'
        AND (public.is_platform_admin()
             OR (public.is_tenant_member(
                   public.storage_path_tenant(name))
                 AND public.tenant_has_permission(
                   public.storage_path_tenant(name),
                   'settings.update')))
      )
      WITH CHECK (
        bucket_id = 'tenant-backups'
        AND (public.is_platform_admin()
             OR (public.is_tenant_member(
                   public.storage_path_tenant(name))
                 AND public.tenant_has_permission(
                   public.storage_path_tenant(name),
                   'settings.update')))
      );
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies
                  WHERE schemaname = 'storage' AND tablename = 'objects'
                    AND policyname = 'tenant_backups_delete_tenant') THEN
    CREATE POLICY "tenant_backups_delete_tenant"
      ON storage.objects FOR DELETE
      USING (
        bucket_id = 'tenant-backups'
        AND (public.is_platform_admin()
             OR (public.is_tenant_member(
                   public.storage_path_tenant(name))
                 AND public.tenant_has_permission(
                   public.storage_path_tenant(name),
                   'settings.update')))
      );
  END IF;
END $$;

-- ── ledger ───────────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version)
VALUES ('086_wave_d_sync')
ON CONFLICT DO NOTHING;

COMMIT;
