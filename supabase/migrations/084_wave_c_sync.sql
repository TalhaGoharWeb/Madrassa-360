-- ═══════════════════════════════════════════════════════════════════
-- 084_wave_c_sync.sql — Wave C: sync/offline Mediums + Lows
-- (deep audit 2026-12-13, Area 5). Apply AFTER 082 (083 is another
-- wave's). Idempotent; safe to re-run. 065/066 posture preserved:
-- this file touches no oracle function and grants EXECUTE on nothing
-- new to authenticated (the seed helper below is migration-only).
--
-- 1. CLOCK-SKEW LWW (Medium): sync_apply_idempotent now returns
--    `server_time` on every outcome. The client (sync_types.dart
--    correctLocalTime) subtracts the device-clock offset before
--    comparing the local payload's updated_at with the server row's
--    server-stamped updated_at, and parks for review when no server
--    time is available instead of full-row-overwriting on a skewed
--    device clock. APPLY THIS BEFORE SHIPPING THE WAVE-C CLIENT, or
--    every normal/attendance conflict parks for manual review
--    (safe, but noisy).
--
-- 2. IDEMPOTENCY RACE/SCOPE (Medium): 050/054 dedupe was
--    check-then-apply with no lock — two concurrent calls with the
--    same operation_id both missed the dedupe read and both applied.
--    Scope was operation_id alone (global PK): the same id under a
--    different tenant/entity/payload could replay or silently lose
--    its dedupe record. Fixes:
--      * pg_advisory_xact_lock(tenant, operation_id) serialises the
--        check-apply-record sequence per operation;
--      * PK becomes (tenant_id, operation_id);
--      * a request fingerprint (entity/entity_id/op/base/payload) is
--        stored; a dedupe hit whose entity, entity_id or fingerprint
--        differs returns {ok:false, reason:'operation_id_reuse'}
--        instead of replaying another operation's result.
--    Auth-before-replay (054) is preserved.
--
-- 3. MIGRATION RE-RUN RE-GRANTS (Medium): old migrations seed
--    permissions with unconditional tenant backfills + label UPDATEs,
--    so re-running one re-grants permissions a tenant deliberately
--    removed and overwrites edited labels. Applied migrations are
--    NOT rewritten, and removed state CANNOT be restored forward —
--    nothing recorded the removal. Forward fix: the seed ledger +
--    public.seed_permission_once() below. Future permission-seeding
--    migrations MUST use it (template in docs/MIGRATION_AUTHORING.md):
--    grants/backfill/label-fill happen only on the first seed of a
--    code; re-runs are no-ops. For a code that already exists from
--    an old migration, insert its ledger row in the same migration
--    BEFORE any helper call, or the helper will treat it as new.
--
-- 4. 068/070 DATA-DEPENDENT APPLY FAILURES (Medium): 068's unique
--    attendance index and 070's donor-phone index + income CHECKs
--    fail the whole file when live data already violates them.
--    Forward hardening below: each guard is (re)installed only when
--    the data is clean; dirty data raises a WARNING with the count
--    and the pre-check query instead of failing unrelated fixes
--    (the 054 REG-P2-014 pattern). Nothing is deleted or rewritten.
--
-- 5. 040 BUCKET DELETE SILENT NO-OP (Low): 040's DELETE on
--    storage.objects/buckets is blocked by Supabase's protect-delete
--    trigger and the exception was swallowed as a NOTICE, so the
--    `documents` bucket may still exist. Below: report loudly. An
--    empty bucket is deleted; a non-empty one is LEFT IN PLACE with
--    a WARNING (objects are user data — remove via the Storage API
--    after confirming contents, never by SQL).
-- ═══════════════════════════════════════════════════════════════════

BEGIN;

-- ── 2a. fingerprint column + composite PK ────────────────────────
ALTER TABLE public.sync_applied_ops
  ADD COLUMN IF NOT EXISTS request_fingerprint TEXT;

DO $$
BEGIN
  -- Replace the global operation_id PK with (tenant_id, operation_id)
  -- if the old shape is still present. Existing rows cannot violate
  -- the composite key (operation_id alone was unique).
  IF EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'public.sync_applied_ops'::regclass
       AND contype = 'p'
       AND pg_get_constraintdef(oid) = 'PRIMARY KEY (operation_id)'
  ) THEN
    ALTER TABLE public.sync_applied_ops
      DROP CONSTRAINT sync_applied_ops_pkey;
    ALTER TABLE public.sync_applied_ops
      ADD CONSTRAINT sync_applied_ops_pkey
      PRIMARY KEY (tenant_id, operation_id);
  END IF;
END $$;

-- ── 1+2b. wrapper: lock, scope check, server_time ────────────────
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

  SELECT result, entity, entity_id, request_fingerprint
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

  v_result := public.sync_apply(
    p_entity, p_entity_id, p_base_revision, p_payload, p_op);

  BEGIN
    INSERT INTO public.sync_applied_ops
      (operation_id, tenant_id, entity, entity_id, result,
       request_fingerprint)
    VALUES
      (p_operation_id, v_tenant, p_entity, p_entity_id, v_result,
       v_fingerprint)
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
  '084 (Wave C): advisory-locked, tenant-scoped idempotent sync_apply '
  'wrapper. Returns server_time on every outcome for client clock-'
  'skew correction; operation_id reuse with a different entity/'
  'payload returns reason=operation_id_reuse instead of replaying.';

-- Preserve 054 execute posture exactly.
REVOKE ALL ON FUNCTION
  public.sync_apply_idempotent(TEXT, UUID, INT, JSONB, TEXT, TEXT)
  FROM PUBLIC;
REVOKE ALL ON FUNCTION
  public.sync_apply_idempotent(TEXT, UUID, INT, JSONB, TEXT, TEXT)
  FROM anon;
GRANT EXECUTE ON FUNCTION
  public.sync_apply_idempotent(TEXT, UUID, INT, JSONB, TEXT, TEXT)
  TO authenticated, service_role;

-- ── 3. permission seed ledger + once-only seed helper ────────────
CREATE TABLE IF NOT EXISTS public.permission_seed_ledger (
  code       TEXT PRIMARY KEY,
  seeded_by  TEXT NOT NULL,
  seeded_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE public.permission_seed_ledger ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.permission_seed_ledger FROM PUBLIC, anon, authenticated;
-- No policies: migration/service role only.

CREATE OR REPLACE FUNCTION public.seed_permission_once(
  p_code          TEXT,
  p_name          TEXT,
  p_module        TEXT,
  p_description   TEXT,
  p_label_urdu    TEXT,
  p_category_urdu TEXT,
  p_sort_order    INT,
  p_role_names    TEXT[],
  p_seeded_by     TEXT
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_rows INT;
BEGIN
  INSERT INTO public.permission_seed_ledger (code, seeded_by)
  VALUES (p_code, p_seeded_by)
  ON CONFLICT (code) DO NOTHING;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows = 0 THEN
    -- Already seeded once: re-running must NOT re-grant permissions
    -- a tenant removed, nor overwrite labels they edited.
    RETURN false;
  END IF;

  INSERT INTO public.permissions
    (code, name, module, description, label_urdu, category_urdu, sort_order)
  VALUES
    (p_code, p_name, p_module, p_description,
     p_label_urdu, p_category_urdu, p_sort_order)
  ON CONFLICT (code) DO NOTHING;

  -- Fill labels only where missing — never overwrite an edited label.
  UPDATE public.permissions
     SET label_urdu = COALESCE(NULLIF(btrim(label_urdu), ''), p_label_urdu),
         category_urdu = COALESCE(NULLIF(btrim(category_urdu), ''),
                                  p_category_urdu),
         sort_order = COALESCE(sort_order, p_sort_order)
   WHERE code = p_code;

  INSERT INTO public.role_permissions (role_id, permission_id)
  SELECT r.id, p.id
    FROM public.roles r
    CROSS JOIN public.permissions p
   WHERE r.name = ANY (p_role_names)
     AND p.code = p_code
  ON CONFLICT (role_id, permission_id) DO NOTHING;

  -- Per-tenant backfill, first seed only (the code never existed
  -- before, so no tenant could have deliberately removed it).
  INSERT INTO public.tenant_role_permissions (tenant_role_id, permission_id)
  SELECT tr.id, p.id
    FROM public.tenant_roles tr
    JOIN public.roles r             ON r.name = tr.template_key
    JOIN public.role_permissions rp ON rp.role_id = r.id
    JOIN public.permissions p       ON p.id = rp.permission_id
   WHERE p.code = p_code
  ON CONFLICT (tenant_role_id, permission_id) DO NOTHING;

  RETURN true;
END;
$$;

COMMENT ON FUNCTION public.seed_permission_once(
  TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, INT, TEXT[], TEXT) IS
  '084 (Wave C): seed a NEW permission code exactly once. Grants, '
  'tenant backfill and label fill happen only on first seed; '
  'migration re-runs are no-ops and cannot re-grant removed '
  'permissions or overwrite edited labels. Migration-only: no '
  'authenticated EXECUTE. See docs/MIGRATION_AUTHORING.md.';

REVOKE ALL ON FUNCTION public.seed_permission_once(
  TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, INT, TEXT[], TEXT)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.seed_permission_once(
  TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, INT, TEXT[], TEXT)
  TO service_role;

-- ── 4a. 068 hardening: attendance unique index ───────────────────
DO $$
DECLARE
  v_dupes INT;
BEGIN
  IF to_regclass('public.attendance') IS NULL
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns
                     WHERE table_schema = 'public'
                       AND table_name = 'attendance'
                       AND column_name = 'timing_id') THEN
    RAISE WARNING '084: attendance/timing_id missing — 068 guard skipped';
    RETURN;
  END IF;
  IF to_regclass('public.ux_attendance_live_timing') IS NOT NULL THEN
    RETURN; -- already installed
  END IF;
  SELECT COUNT(*) INTO v_dupes FROM (
    SELECT 1 FROM public.attendance
     WHERE deleted_at IS NULL
     GROUP BY tenant_id, student_id, date, timing_id
    HAVING COUNT(*) > 1
  ) d;
  IF v_dupes > 0 THEN
    RAISE WARNING '084: % duplicate live attendance group(s) on '
      '(tenant_id, student_id, date, timing_id); '
      'ux_attendance_live_timing NOT created — resolve duplicates '
      'and re-run 084. Pre-check: SELECT tenant_id, student_id, '
      'date, timing_id, COUNT(*) FROM attendance WHERE deleted_at '
      'IS NULL GROUP BY 1,2,3,4 HAVING COUNT(*) > 1', v_dupes;
  ELSE
    CREATE UNIQUE INDEX ux_attendance_live_timing
      ON public.attendance (tenant_id, student_id, date, timing_id)
      WHERE deleted_at IS NULL;
  END IF;
END $$;

-- ── 4b. 070 hardening: donor phone index + income CHECKs ─────────
DO $$
DECLARE
  v_dupes INT;
  v_bad   INT;
BEGIN
  IF to_regclass('public.donors') IS NOT NULL
     AND to_regclass('public.ux_donors_tenant_phone') IS NULL THEN
    SELECT COUNT(*) INTO v_dupes FROM (
      SELECT 1 FROM public.donors
       WHERE phone IS NOT NULL AND btrim(phone) <> ''
       GROUP BY tenant_id, phone
      HAVING COUNT(*) > 1
    ) d;
    IF v_dupes > 0 THEN
      RAISE WARNING '084: % duplicate donor phone group(s); '
        'ux_donors_tenant_phone NOT created — merge duplicates and '
        're-run 084', v_dupes;
    ELSE
      CREATE UNIQUE INDEX ux_donors_tenant_phone
        ON public.donors (tenant_id, phone)
        WHERE phone IS NOT NULL AND btrim(phone) <> '';
    END IF;
  END IF;

  IF to_regclass('public.income') IS NULL
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns
                     WHERE table_schema = 'public'
                       AND table_name = 'income'
                       AND column_name = 'method') THEN
    RAISE WARNING '084: income/method missing — 070 CHECK guards skipped';
    RETURN;
  END IF;

  -- income_method_check (070): install NOT VALID, validate if clean.
  IF NOT EXISTS (SELECT 1 FROM pg_constraint
                  WHERE conname = 'income_method_check'
                    AND conrelid = 'public.income'::regclass) THEN
    ALTER TABLE public.income
      ADD CONSTRAINT income_method_check
      CHECK (method IS NULL OR method IN
        ('cash','bank_transfer','jazzcash','easypaisa','cheque','other'))
      NOT VALID;
  END IF;
  SELECT COUNT(*) INTO v_bad FROM public.income
   WHERE method IS NOT NULL AND method NOT IN
     ('cash','bank_transfer','jazzcash','easypaisa','cheque','other');
  IF v_bad > 0 THEN
    RAISE WARNING '084: % income row(s) violate income_method_check; '
      'constraint left NOT VALID (new writes still checked) — fix '
      'the values and re-run 084', v_bad;
  ELSE
    ALTER TABLE public.income VALIDATE CONSTRAINT income_method_check;
  END IF;

  -- income_source_type_check (070 widened set).
  IF NOT EXISTS (SELECT 1 FROM pg_constraint
                  WHERE conname = 'income_source_type_check'
                    AND conrelid = 'public.income'::regclass) THEN
    ALTER TABLE public.income
      ADD CONSTRAINT income_source_type_check
      CHECK (source_type IN
        ('donation','zakat','sadqa','fitrana','construction','fee','other'))
      NOT VALID;
  END IF;
  SELECT COUNT(*) INTO v_bad FROM public.income
   WHERE source_type NOT IN
     ('donation','zakat','sadqa','fitrana','construction','fee','other');
  IF v_bad > 0 THEN
    RAISE WARNING '084: % income row(s) violate '
      'income_source_type_check; constraint left NOT VALID — fix '
      'the values and re-run 084', v_bad;
  ELSE
    ALTER TABLE public.income VALIDATE CONSTRAINT income_source_type_check;
  END IF;
END $$;

-- ── 5. 040 documents bucket: report, never silently no-op ────────
DO $$
DECLARE
  v_objects INT;
BEGIN
  IF to_regclass('storage.buckets') IS NULL THEN
    RETURN; -- non-Supabase local Postgres: nothing to report
  END IF;
  IF NOT EXISTS (SELECT 1 FROM storage.buckets WHERE id = 'documents') THEN
    RETURN; -- 040 cleanup actually happened
  END IF;
  SELECT COUNT(*) INTO v_objects
    FROM storage.objects WHERE bucket_id = 'documents';
  IF v_objects > 0 THEN
    RAISE WARNING '084: storage bucket ''documents'' still exists '
      'with % object(s) — 040 SQL delete was blocked (protect-delete '
      'trigger) and swallowed. Objects are user data: inspect and '
      'remove via the Storage API/dashboard, then delete the bucket '
      'there. NOT deleted by this migration.', v_objects;
    RETURN;
  END IF;
  BEGIN
    DELETE FROM storage.buckets WHERE id = 'documents';
    RAISE WARNING '084: empty storage bucket ''documents'' deleted '
      '(040 cleanup completed)';
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING '084: storage bucket ''documents'' is empty but '
      'SQL delete failed (%); delete it via the Storage API/dashboard',
      SQLERRM;
  END;
END $$;

INSERT INTO public.schema_migrations(version)
VALUES ('084_wave_c_sync')
ON CONFLICT DO NOTHING;

COMMIT;
