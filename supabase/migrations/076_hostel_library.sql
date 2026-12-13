-- ═══════════════════════════════════════════════════════════════════
-- 076_hostel_library.sql — Phase 15b: hostel + library complete
-- (دارالاقامہ + کتب خانہ)
--
-- STUDY VERDICT:
--   * Hostel had NO tables at all — only an honest
--     UnavailableHostelRepository + dashboard empty state. New
--     tables here, direct-Supabase write path (067/073 pattern),
--     RLS-enforced; editing/roll-call requires connectivity,
--     stated in the UI.
--   * Library legacy tables (library_books / book_issues) ARE
--     usable: tenant-retrofitted (006), RLS library.view/manage
--     (007), local-first Drift + sync_apply entities with a full
--     screen. They are EXTENDED, not replaced: + shelf column,
--     guardian read clause, library.issue write code.
--
-- Hostel structure is enforced, not UI-only:
--   * one ACTIVE allocation per student (partial unique);
--   * one ACTIVE allocation per room+bed (partial unique);
--   * room capacity via trigger (active allocations in a room may
--     not exceed hostel_rooms.capacity) — a CHECK cannot count
--     rows, so a BEFORE INSERT/UPDATE trigger raises a clear
--     error the client maps to Urdu.
--   * night roll-call is a DEDICATED table, not attendance with a
--     fake timing: roll-call is per-room residence presence, not
--     a class register; coupling would pollute attendance counts.
-- Cross-tenant links blocked structurally (068/073 pattern):
-- composite FKs (room_id, tenant_id), (student_id, tenant_id)
-- [students anchor from 073].
--
-- Library issue code: book_issues sync writes required
-- library.manage (034 sync_required_permission). Redefined below
-- (verbatim 034 body, one CASE changed): insert/update require
-- library.issue, delete stays library.manage. Every role/tenant
-- role holding library.manage is backfilled library.issue so no
-- existing librarian loses the ability to issue. The client no
-- longer writes available_copies on issue/return (that needed
-- manage and return never incremented it — copies drifted);
-- availability is derived: total_copies − active issues.
-- Fine: recorded amount on the issue row (existing `fine`
-- column). Posting fines into finance income is DEFERRED — no
-- clean pattern exists without inventing a fund type; never fake.
--
-- Codes: hostel.view/manage + library.view/manage already exist
-- (005/019). New: hostel.rollcall, library.issue.
-- Grants:
--   * hostel.rollcall: tenant_owner, tenant_admin, mohtamim,
--     naib_mohtamim, nazim_darul_iqama, warden, hostel_manager.
--   * library.issue: tenant_owner, tenant_admin, mohtamim,
--     naib_mohtamim, librarian + manage-holder backfill.
-- Existing tenants via 054 per-tenant backfill; new tenants via
-- provision_role_templates (021).
--
-- RLS:
--   * hostel rooms/allocations SELECT: hostel.view, OR guardian
--     of the allocated student (allocations; rooms guardian read
--     so the parent can see the room name).
--   * rooms/allocations INSERT/UPDATE/DELETE: hostel.manage
--     (vacate = UPDATE vacated_on; delete = correcting mistakes).
--   * roll_calls SELECT: hostel.view OR guardian of student;
--     INSERT/UPDATE: hostel.rollcall; no DELETE (corrections flip
--     status, 067 posture).
--   * library_books SELECT: library.view OR guardian of any
--     student (catalogue a parent needs for issued-book titles);
--     writes stay library.manage.
--   * book_issues SELECT: library.view OR guardian of borrower
--     student (borrower_id is legacy TEXT — matched as text);
--     INSERT/UPDATE: library.issue OR library.manage.
-- Tenant identity from trusted auth context; function grants
-- untouched (065/066 posture preserved).
--
-- Idempotent: CREATE TABLE/INDEX IF NOT EXISTS, ADD COLUMN IF
-- NOT EXISTS, DROP POLICY/TRIGGER IF EXISTS + CREATE,
-- ON CONFLICT DO NOTHING throughout.
-- ═══════════════════════════════════════════════════════════════════

-- ── hostel tables ────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.hostel_rooms (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name        TEXT NOT NULL CHECK (char_length(btrim(name)) > 0),
  block       TEXT,
  floor       TEXT,
  capacity    INT NOT NULL DEFAULT 0 CHECK (capacity >= 0),
  notes       TEXT,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT hostel_rooms_id_tenant_unique UNIQUE (id, tenant_id)
);

CREATE TABLE IF NOT EXISTS public.hostel_allocations (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id     UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  room_id       UUID NOT NULL,
  student_id    UUID NOT NULL,
  bed_no        TEXT,
  allocated_on  DATE NOT NULL DEFAULT CURRENT_DATE,
  vacated_on    DATE,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT hostel_allocations_id_tenant_unique UNIQUE (id, tenant_id),
  CONSTRAINT hostel_allocations_room_fk
    FOREIGN KEY (room_id, tenant_id)
    REFERENCES public.hostel_rooms(id, tenant_id) ON DELETE RESTRICT,
  CONSTRAINT hostel_allocations_student_fk
    FOREIGN KEY (student_id, tenant_id)
    REFERENCES public.students(id, tenant_id) ON DELETE RESTRICT,
  CONSTRAINT hostel_allocations_dates
    CHECK (vacated_on IS NULL OR vacated_on >= allocated_on)
);

-- One active bed per student; one active student per room+bed.
CREATE UNIQUE INDEX IF NOT EXISTS ux_hostel_alloc_active_student
  ON public.hostel_allocations (tenant_id, student_id)
  WHERE vacated_on IS NULL;
CREATE UNIQUE INDEX IF NOT EXISTS ux_hostel_alloc_active_bed
  ON public.hostel_allocations (tenant_id, room_id, bed_no)
  WHERE vacated_on IS NULL AND bed_no IS NOT NULL AND btrim(bed_no) <> '';

CREATE TABLE IF NOT EXISTS public.hostel_roll_calls (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  room_id     UUID NOT NULL,
  student_id  UUID NOT NULL,
  roll_date   DATE NOT NULL DEFAULT CURRENT_DATE,
  status      TEXT NOT NULL
              CHECK (status IN ('present', 'absent', 'on_leave')),
  marked_by   UUID,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT hostel_roll_calls_id_tenant_unique UNIQUE (id, tenant_id),
  CONSTRAINT hostel_roll_calls_room_fk
    FOREIGN KEY (room_id, tenant_id)
    REFERENCES public.hostel_rooms(id, tenant_id) ON DELETE RESTRICT,
  CONSTRAINT hostel_roll_calls_student_fk
    FOREIGN KEY (student_id, tenant_id)
    REFERENCES public.students(id, tenant_id) ON DELETE RESTRICT,
  CONSTRAINT hostel_roll_calls_unique
    UNIQUE (tenant_id, room_id, student_id, roll_date)
);

-- Capacity guard: active allocations in a room <= capacity.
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
   WHERE id = NEW.room_id AND tenant_id = NEW.tenant_id;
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

DROP TRIGGER IF EXISTS hostel_allocations_capacity
  ON public.hostel_allocations;
CREATE TRIGGER hostel_allocations_capacity
  BEFORE INSERT OR UPDATE ON public.hostel_allocations
  FOR EACH ROW EXECUTE FUNCTION public.hostel_capacity_guard();

DROP TRIGGER IF EXISTS hostel_rooms_set_updated_at ON public.hostel_rooms;
CREATE TRIGGER hostel_rooms_set_updated_at
  BEFORE UPDATE ON public.hostel_rooms
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
DROP TRIGGER IF EXISTS hostel_allocations_set_updated_at
  ON public.hostel_allocations;
CREATE TRIGGER hostel_allocations_set_updated_at
  BEFORE UPDATE ON public.hostel_allocations
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
DROP TRIGGER IF EXISTS hostel_roll_calls_set_updated_at
  ON public.hostel_roll_calls;
CREATE TRIGGER hostel_roll_calls_set_updated_at
  BEFORE UPDATE ON public.hostel_roll_calls
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ── library extension ────────────────────────────────────────────
ALTER TABLE public.library_books
  ADD COLUMN IF NOT EXISTS shelf TEXT;

-- ── permission codes ─────────────────────────────────────────────
INSERT INTO public.permissions
  (code, name, module, description, label_urdu, category_urdu, sort_order)
VALUES
  ('hostel.rollcall', 'Hostel Roll Call', 'hostel',
   'Mark night roll-call for hostel rooms',
   'رات کی حاضری لگانا', 'دارالاقامہ', 3),
  ('library.issue', 'Issue Books', 'library',
   'Issue and return library books',
   'کتاب جاری اور واپس کرنا', 'کتب خانہ', 3)
ON CONFLICT (code) DO NOTHING;

UPDATE public.permissions SET label_urdu = 'رات کی حاضری لگانا',
  category_urdu = 'دارالاقامہ', sort_order = 3
  WHERE code = 'hostel.rollcall';
UPDATE public.permissions SET label_urdu = 'کتاب جاری اور واپس کرنا',
  category_urdu = 'کتب خانہ', sort_order = 3
  WHERE code = 'library.issue';

-- ── global grants ────────────────────────────────────────────────
INSERT INTO public.role_permissions (role_id, permission_id)
SELECT r.id, p.id
  FROM public.roles r
 CROSS JOIN public.permissions p
 WHERE r.name IN ('tenant_owner', 'tenant_admin', 'mohtamim',
                  'naib_mohtamim', 'nazim_darul_iqama', 'warden',
                  'hostel_manager')
   AND p.code = 'hostel.rollcall'
ON CONFLICT (role_id, permission_id) DO NOTHING;

INSERT INTO public.role_permissions (role_id, permission_id)
SELECT r.id, p.id
  FROM public.roles r
 CROSS JOIN public.permissions p
 WHERE r.name IN ('tenant_owner', 'tenant_admin', 'mohtamim',
                  'naib_mohtamim', 'librarian')
   AND p.code = 'library.issue'
ON CONFLICT (role_id, permission_id) DO NOTHING;

-- Manage holders keep issuing: issue follows manage globally…
INSERT INTO public.role_permissions (role_id, permission_id)
SELECT rp.role_id, p.id
  FROM public.role_permissions rp
  JOIN public.permissions pm ON pm.id = rp.permission_id
                              AND pm.code = 'library.manage'
 CROSS JOIN public.permissions p
 WHERE p.code = 'library.issue'
ON CONFLICT (role_id, permission_id) DO NOTHING;

-- ── per-tenant backfill (054 pattern) ────────────────────────────
INSERT INTO public.tenant_role_permissions (tenant_role_id, permission_id)
SELECT tr.id, p.id
  FROM public.tenant_roles tr
  JOIN public.roles r             ON r.name = tr.template_key
  JOIN public.role_permissions rp ON rp.role_id = r.id
  JOIN public.permissions p       ON p.id = rp.permission_id
 WHERE p.code IN ('hostel.rollcall', 'library.issue')
ON CONFLICT (tenant_role_id, permission_id) DO NOTHING;

-- …and per tenant role already holding library.manage.
INSERT INTO public.tenant_role_permissions (tenant_role_id, permission_id)
SELECT trp.tenant_role_id, p.id
  FROM public.tenant_role_permissions trp
  JOIN public.permissions pm ON pm.id = trp.permission_id
                              AND pm.code = 'library.manage'
 CROSS JOIN public.permissions p
 WHERE p.code = 'library.issue'
ON CONFLICT (tenant_role_id, permission_id) DO NOTHING;

-- ── sync permission: book_issues writes need library.issue ──────
-- Verbatim 034 body; only the book_issues CASE changed.
CREATE OR REPLACE FUNCTION public.sync_required_permission(p_entity TEXT, p_op TEXT)
RETURNS TEXT
LANGUAGE sql
IMMUTABLE
SET search_path = public
AS $$
  SELECT CASE p_entity
    WHEN 'darjas' THEN 'academics.manage'
    WHEN 'classes' THEN 'academics.manage'
    WHEN 'darja_sections' THEN 'academics.manage'
    WHEN 'students' THEN CASE p_op
      WHEN 'insert' THEN 'students.create'
      WHEN 'update' THEN 'students.update'
      WHEN 'delete' THEN 'students.delete' END
    WHEN 'staff' THEN CASE p_op
      WHEN 'insert' THEN 'staff.create'
      WHEN 'update' THEN 'staff.update'
      WHEN 'delete' THEN 'staff.delete' END
    WHEN 'attendance' THEN CASE p_op
      WHEN 'insert' THEN 'attendance.mark'
      WHEN 'update' THEN 'attendance.edit'
      WHEN 'delete' THEN 'attendance.delete' END
    WHEN 'fees' THEN CASE p_op
      WHEN 'insert' THEN 'fees.create'
      WHEN 'update' THEN 'fees.collect'
      WHEN 'delete' THEN 'fees.delete' END
    WHEN 'exams' THEN CASE p_op
      WHEN 'insert' THEN 'exams.create'
      WHEN 'update' THEN 'exams.update'
      WHEN 'delete' THEN 'exams.delete' END
    WHEN 'results' THEN CASE p_op
      WHEN 'insert' THEN 'results.enter'
      ELSE 'results.edit' END
    WHEN 'announcements' THEN 'announcements.send'
    WHEN 'library_books' THEN 'library.manage'
    WHEN 'book_issues' THEN CASE p_op
      WHEN 'delete' THEN 'library.manage'
      ELSE 'library.issue' END
    WHEN 'finance_transactions' THEN CASE p_op
      WHEN 'insert' THEN 'finance.create'
      WHEN 'update' THEN 'finance.update'
      WHEN 'delete' THEN 'finance.delete' END
    WHEN 'accounts' THEN CASE p_op
      WHEN 'insert' THEN 'finance.create'
      WHEN 'update' THEN 'finance.update'
      WHEN 'delete' THEN 'finance.delete' END
    WHEN 'fee_structures' THEN CASE p_op
      WHEN 'delete' THEN 'fees.delete'
      ELSE 'fees.create' END
    WHEN 'fee_items' THEN CASE p_op
      WHEN 'delete' THEN 'fees.delete'
      ELSE 'fees.create' END
    WHEN 'invoices' THEN CASE p_op
      WHEN 'insert' THEN 'fees.create'
      WHEN 'update' THEN 'fees.collect'
      WHEN 'delete' THEN 'fees.delete' END
    WHEN 'invoice_items' THEN CASE p_op
      WHEN 'insert' THEN 'fees.create'
      WHEN 'update' THEN 'fees.collect'
      WHEN 'delete' THEN 'fees.delete' END
    WHEN 'payments' THEN CASE p_op
      WHEN 'delete' THEN 'fees.delete'
      ELSE 'fees.collect' END
    WHEN 'payment_allocations' THEN CASE p_op
      WHEN 'delete' THEN 'fees.delete'
      ELSE 'fees.collect' END
    WHEN 'refunds' THEN CASE p_op
      WHEN 'delete' THEN 'fees.delete'
      ELSE 'fees.refund' END
    WHEN 'discounts' THEN CASE p_op
      WHEN 'insert' THEN 'fees.create'
      WHEN 'update' THEN 'fees.collect'
      WHEN 'delete' THEN 'fees.delete' END
    WHEN 'scholarships' THEN CASE p_op
      WHEN 'insert' THEN 'fees.create'
      WHEN 'update' THEN 'fees.collect'
      WHEN 'delete' THEN 'fees.delete' END
    WHEN 'expenses' THEN CASE p_op
      WHEN 'insert' THEN 'finance.create'
      WHEN 'update' THEN 'finance.update'
      WHEN 'delete' THEN 'finance.delete' END
    WHEN 'income' THEN CASE p_op
      WHEN 'insert' THEN 'finance.create'
      WHEN 'update' THEN 'finance.update'
      WHEN 'delete' THEN 'finance.delete' END
    ELSE NULL
  END
$$;

-- ── RLS: hostel ──────────────────────────────────────────────────
ALTER TABLE public.hostel_rooms ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.hostel_allocations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.hostel_roll_calls ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.hostel_rooms FROM PUBLIC, anon;
REVOKE ALL ON public.hostel_allocations FROM PUBLIC, anon;
REVOKE ALL ON public.hostel_roll_calls FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE, DELETE
  ON public.hostel_rooms TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE
  ON public.hostel_allocations TO authenticated;
GRANT SELECT, INSERT, UPDATE
  ON public.hostel_roll_calls TO authenticated;

DROP POLICY IF EXISTS hostel_rooms_select_tenant ON public.hostel_rooms;
CREATE POLICY hostel_rooms_select_tenant
  ON public.hostel_rooms FOR SELECT USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(hostel_rooms.tenant_id)
        AND (public.tenant_has_permission(
               hostel_rooms.tenant_id, 'hostel.view')
             OR EXISTS (
               SELECT 1 FROM public.students s
               WHERE s.tenant_id = hostel_rooms.tenant_id
                 AND public.is_guardian_of(hostel_rooms.tenant_id, s.id))))
  );
DROP POLICY IF EXISTS hostel_rooms_insert_tenant ON public.hostel_rooms;
CREATE POLICY hostel_rooms_insert_tenant
  ON public.hostel_rooms FOR INSERT WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(hostel_rooms.tenant_id)
        AND public.tenant_has_permission(
          hostel_rooms.tenant_id, 'hostel.manage'))
  );
DROP POLICY IF EXISTS hostel_rooms_update_tenant ON public.hostel_rooms;
CREATE POLICY hostel_rooms_update_tenant
  ON public.hostel_rooms FOR UPDATE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(hostel_rooms.tenant_id)
        AND public.tenant_has_permission(
          hostel_rooms.tenant_id, 'hostel.manage'))
  ) WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(hostel_rooms.tenant_id)
        AND public.tenant_has_permission(
          hostel_rooms.tenant_id, 'hostel.manage'))
  );
DROP POLICY IF EXISTS hostel_rooms_delete_tenant ON public.hostel_rooms;
CREATE POLICY hostel_rooms_delete_tenant
  ON public.hostel_rooms FOR DELETE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(hostel_rooms.tenant_id)
        AND public.tenant_has_permission(
          hostel_rooms.tenant_id, 'hostel.manage'))
  );

DROP POLICY IF EXISTS hostel_allocations_select_tenant
  ON public.hostel_allocations;
CREATE POLICY hostel_allocations_select_tenant
  ON public.hostel_allocations FOR SELECT USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(hostel_allocations.tenant_id)
        AND (public.tenant_has_permission(
               hostel_allocations.tenant_id, 'hostel.view')
             OR public.is_guardian_of(
               hostel_allocations.tenant_id,
               hostel_allocations.student_id)))
  );
DROP POLICY IF EXISTS hostel_allocations_insert_tenant
  ON public.hostel_allocations;
CREATE POLICY hostel_allocations_insert_tenant
  ON public.hostel_allocations FOR INSERT WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(hostel_allocations.tenant_id)
        AND public.tenant_has_permission(
          hostel_allocations.tenant_id, 'hostel.manage'))
  );
DROP POLICY IF EXISTS hostel_allocations_update_tenant
  ON public.hostel_allocations;
CREATE POLICY hostel_allocations_update_tenant
  ON public.hostel_allocations FOR UPDATE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(hostel_allocations.tenant_id)
        AND public.tenant_has_permission(
          hostel_allocations.tenant_id, 'hostel.manage'))
  ) WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(hostel_allocations.tenant_id)
        AND public.tenant_has_permission(
          hostel_allocations.tenant_id, 'hostel.manage'))
  );
DROP POLICY IF EXISTS hostel_allocations_delete_tenant
  ON public.hostel_allocations;
CREATE POLICY hostel_allocations_delete_tenant
  ON public.hostel_allocations FOR DELETE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(hostel_allocations.tenant_id)
        AND public.tenant_has_permission(
          hostel_allocations.tenant_id, 'hostel.manage'))
  );

DROP POLICY IF EXISTS hostel_roll_calls_select_tenant
  ON public.hostel_roll_calls;
CREATE POLICY hostel_roll_calls_select_tenant
  ON public.hostel_roll_calls FOR SELECT USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(hostel_roll_calls.tenant_id)
        AND (public.tenant_has_permission(
               hostel_roll_calls.tenant_id, 'hostel.view')
             OR public.is_guardian_of(
               hostel_roll_calls.tenant_id,
               hostel_roll_calls.student_id)))
  );
DROP POLICY IF EXISTS hostel_roll_calls_insert_tenant
  ON public.hostel_roll_calls;
CREATE POLICY hostel_roll_calls_insert_tenant
  ON public.hostel_roll_calls FOR INSERT WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(hostel_roll_calls.tenant_id)
        AND public.tenant_has_permission(
          hostel_roll_calls.tenant_id, 'hostel.rollcall'))
  );
DROP POLICY IF EXISTS hostel_roll_calls_update_tenant
  ON public.hostel_roll_calls;
CREATE POLICY hostel_roll_calls_update_tenant
  ON public.hostel_roll_calls FOR UPDATE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(hostel_roll_calls.tenant_id)
        AND public.tenant_has_permission(
          hostel_roll_calls.tenant_id, 'hostel.rollcall'))
  ) WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(hostel_roll_calls.tenant_id)
        AND public.tenant_has_permission(
          hostel_roll_calls.tenant_id, 'hostel.rollcall'))
  );

-- ── RLS: library (replace 007 policies, same names) ──────────────
DROP POLICY IF EXISTS library_books_select_tenant
  ON public.library_books;
CREATE POLICY library_books_select_tenant
  ON public.library_books FOR SELECT USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(library_books.tenant_id)
        AND (public.tenant_has_permission(
               library_books.tenant_id, 'library.view')
             OR EXISTS (
               SELECT 1 FROM public.students s
               WHERE s.tenant_id = library_books.tenant_id
                 AND public.is_guardian_of(
                   library_books.tenant_id, s.id))))
  );

DROP POLICY IF EXISTS book_issues_select_tenant ON public.book_issues;
CREATE POLICY book_issues_select_tenant
  ON public.book_issues FOR SELECT USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(book_issues.tenant_id)
        AND (public.tenant_has_permission(
               book_issues.tenant_id, 'library.view')
             OR EXISTS (
               SELECT 1 FROM public.students s
               WHERE s.tenant_id = book_issues.tenant_id
                 AND s.id::text = book_issues.borrower_id
                 AND public.is_guardian_of(
                   book_issues.tenant_id, s.id))))
  );
DROP POLICY IF EXISTS book_issues_insert_tenant ON public.book_issues;
CREATE POLICY book_issues_insert_tenant
  ON public.book_issues FOR INSERT WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(book_issues.tenant_id)
        AND (public.tenant_has_permission(
               book_issues.tenant_id, 'library.issue')
             OR public.tenant_has_permission(
               book_issues.tenant_id, 'library.manage')))
  );
DROP POLICY IF EXISTS book_issues_update_tenant ON public.book_issues;
CREATE POLICY book_issues_update_tenant
  ON public.book_issues FOR UPDATE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(book_issues.tenant_id)
        AND (public.tenant_has_permission(
               book_issues.tenant_id, 'library.issue')
             OR public.tenant_has_permission(
               book_issues.tenant_id, 'library.manage')))
  ) WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(book_issues.tenant_id)
        AND (public.tenant_has_permission(
               book_issues.tenant_id, 'library.issue')
             OR public.tenant_has_permission(
               book_issues.tenant_id, 'library.manage')))
  );

-- ── ledger ───────────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version)
VALUES ('076_hostel_library')
ON CONFLICT DO NOTHING;
