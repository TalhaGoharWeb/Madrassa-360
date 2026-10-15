-- ─────────────────────────────────────────────────────────────
-- 052_student_hardening.sql — student management credibility fixes
--
-- Adds the columns the student write path needs for a principal-proof
-- register, plus the uniqueness backing for roll numbers and the
-- duplicate-admission guard:
--
--   students.section  TEXT  — class section (الف/ب/ج/د), '' = unset
--   students.status    TEXT  — active | left | transferred | graduated
--                                (is_active stays the live flag:
--                                 is_active = (status = 'active'))
--
-- Idempotent-safe: every statement is IF NOT EXISTS / guarded by a
-- catalog check, so re-running is a no-op. New columns flow through the
-- generic sync_apply RPC untouched (jsonb_populate_record intersects the
-- payload with information_schema), so no RPC change is needed.
-- ─────────────────────────────────────────────────────────────

-- ── 1) section column ──────────────────────────────────────────
ALTER TABLE public.students
  ADD COLUMN IF NOT EXISTS section TEXT NOT NULL DEFAULT '';

COMMENT ON COLUMN public.students.section IS
  'Class section (الف/ب/ج/د); empty string when not assigned.';

-- ── 2) status column + lifecycle check ─────────────────────────
ALTER TABLE public.students
  ADD COLUMN IF NOT EXISTS status TEXT NOT NULL DEFAULT 'active';

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'students_status_check'
      AND conrelid = 'public.students'::regclass
  ) THEN
    ALTER TABLE public.students
      ADD CONSTRAINT students_status_check
      CHECK (status IN ('active', 'left', 'transferred', 'graduated'));
  END IF;
END $$;

COMMENT ON COLUMN public.students.status IS
  'Lifecycle: active | left | transferred | graduated. '
  'is_active mirrors (status = ''active'') and remains the query flag.';

-- Keep is_active consistent for rows written before the client started
-- sending status explicitly.
UPDATE public.students
   SET is_active = (status = 'active')
 WHERE is_active IS DISTINCT FROM (status = 'active');

-- ── 3) roll number uniqueness (tenant-scoped, live rows) ───────
-- Backs the auto-assignment: two live students in one tenant can never
-- share a roll number. Blank roll numbers (legacy rows) are excluded so
-- the backfill below never violates the index.
CREATE UNIQUE INDEX IF NOT EXISTS ux_students_roll_no
  ON public.students (tenant_id, roll_no)
  WHERE deleted_at IS NULL AND roll_no <> '';

-- ── 4) duplicate-admission guard (tenant-scoped, live rows) ────
-- Same normalized name + father name + class cannot be admitted twice.
-- The client checks first and shows a friendly Urdu message; this index
-- is the race-proof backstop (double-tap / two devices).
CREATE UNIQUE INDEX IF NOT EXISTS ux_students_identity
  ON public.students (tenant_id, lower(btrim(name)), lower(btrim(father_name)), class_id)
  WHERE deleted_at IS NULL;

-- ── ledger ─────────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version)
VALUES ('052_student_hardening')
ON CONFLICT DO NOTHING;
