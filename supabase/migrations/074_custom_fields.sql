-- ═══════════════════════════════════════════════════════════════════
-- 074_custom_fields.sql — Phase 14g: tenant-defined custom fields
-- (اپنے خانے) on student / staff forms.
--
-- Each madrasa defines its own extra fields (blood group, transport
-- route, hostel room, …). Definitions live in
-- custom_field_definitions; VALUES live in a `custom_values` jsonb
-- column on students + staff, keyed by definition id.
--
-- Why jsonb on the row (not a values table): students/staff are
-- local-first Drift-envelope entities — the envelope `data` JSON is
-- the model's toJson() whole, queued to sync_apply, which builds
-- its writable column list from information_schema (068/071
-- pattern). A jsonb column therefore rides the existing sync path
-- with no Drift schema change, no codegen and no sync_apply
-- redefinition; last-writer-wins per record is already the model.
-- A values table would need a new sync entity (disproportionate,
-- same reasoning as 067/073) and would break offline form saves.
-- Old clients: sync_apply update writes only payload keys, so an
-- old client editing a record never nulls custom_values; a new
-- client against a pre-074 server has the unknown key dropped by
-- the column intersection (values stay in the local envelope and
-- ride the next edit after 074 lands — 071 behaviour).
--
-- RLS mirrors tenant_settings (004): member read, tenant-admin
-- write. No new permission code — managing definitions is a
-- settings act (settings.update gates the UI; is_tenant_admin is
-- the server authority, exactly like tenant_settings). Values
-- inherit the students/staff row policies (007 + 069 guardian
-- select), so no policy change there.
--
-- Deactivation, never deletion: is_active=false hides the field
-- from forms/profiles; stored values are retained and reappear if
-- the field is reactivated. No DELETE grant/policy (067 posture).
-- The label uniqueness index covers ACTIVE rows only, so a
-- deactivated label can be reused.
--
-- Idempotent: CREATE TABLE/INDEX IF NOT EXISTS, ADD COLUMN IF NOT
-- EXISTS, DROP POLICY/TRIGGER IF EXISTS + CREATE, ON CONFLICT DO
-- NOTHING. Function grants untouched (065/066 posture preserved).
-- ═══════════════════════════════════════════════════════════════════

CREATE TABLE IF NOT EXISTS public.custom_field_definitions (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id     UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  entity        TEXT NOT NULL CHECK (entity IN ('student', 'staff')),
  label_urdu    TEXT NOT NULL CHECK (btrim(label_urdu) <> ''),
  label_english TEXT,
  field_type    TEXT NOT NULL DEFAULT 'text'
                CHECK (field_type IN ('text', 'number', 'date', 'select', 'yes_no')),
  options       JSONB NOT NULL DEFAULT '[]'::jsonb,
  is_required   BOOLEAN NOT NULL DEFAULT FALSE,
  sort_order    INTEGER NOT NULL DEFAULT 0,
  is_active     BOOLEAN NOT NULL DEFAULT TRUE,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- One active field per label per entity per tenant.
CREATE UNIQUE INDEX IF NOT EXISTS ux_custom_fields_active_label
  ON public.custom_field_definitions (tenant_id, entity, label_urdu)
  WHERE is_active;

CREATE INDEX IF NOT EXISTS ix_custom_fields_tenant_entity
  ON public.custom_field_definitions (tenant_id, entity, sort_order);

DROP TRIGGER IF EXISTS custom_field_definitions_set_updated_at
  ON public.custom_field_definitions;
CREATE TRIGGER custom_field_definitions_set_updated_at
  BEFORE UPDATE ON public.custom_field_definitions
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.custom_field_definitions ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.custom_field_definitions FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE ON public.custom_field_definitions
  TO authenticated;

-- Member read (forms/profiles/import need the definitions).
DROP POLICY IF EXISTS "members read custom field definitions"
  ON public.custom_field_definitions;
CREATE POLICY "members read custom field definitions"
  ON public.custom_field_definitions FOR SELECT
  USING (public.is_tenant_member(tenant_id));

-- Tenant-admin write (tenant_settings 004 pattern). No DELETE
-- policy: deactivation only, values retained.
DROP POLICY IF EXISTS "tenant admins manage custom field definitions"
  ON public.custom_field_definitions;
CREATE POLICY "tenant admins manage custom field definitions"
  ON public.custom_field_definitions FOR INSERT
  WITH CHECK (public.is_tenant_admin(tenant_id));

DROP POLICY IF EXISTS "tenant admins update custom field definitions"
  ON public.custom_field_definitions;
CREATE POLICY "tenant admins update custom field definitions"
  ON public.custom_field_definitions FOR UPDATE
  USING (public.is_tenant_admin(tenant_id))
  WITH CHECK (public.is_tenant_admin(tenant_id));

-- ── values: jsonb on the record rows ─────────────────────────────
ALTER TABLE public.students
  ADD COLUMN IF NOT EXISTS custom_values JSONB NOT NULL DEFAULT '{}'::jsonb;
ALTER TABLE public.staff
  ADD COLUMN IF NOT EXISTS custom_values JSONB NOT NULL DEFAULT '{}'::jsonb;

COMMENT ON TABLE public.custom_field_definitions IS
  '074: tenant-defined extra fields for student/staff forms '
  '(اپنے خانے). Member read / tenant-admin write (004 pattern); '
  'deactivate, never delete.';
COMMENT ON COLUMN public.students.custom_values IS
  '074: custom field values keyed by custom_field_definitions.id.';
COMMENT ON COLUMN public.staff.custom_values IS
  '074: custom field values keyed by custom_field_definitions.id.';

-- ── ledger ───────────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version)
VALUES ('074_custom_fields')
ON CONFLICT DO NOTHING;
