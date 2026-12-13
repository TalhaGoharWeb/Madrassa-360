-- ═══════════════════════════════════════════════════════════════════
-- 071_admission_fields.sql — Phase 14d: admission form record fields
--
-- Owner supplied real admission templates (Wifaq ul Madaris exam
-- admission form + sharait, Tadrees ul Quran Academy admission form,
-- Jamia tus Salihat lil Banat admission form + sharait) and ordered
-- the app's admission record/printables brought to that standard.
-- Templates are field/structure reference only; layout and sharait
-- wording in the app are original and tenant-editable.
--
-- New student columns (all nullable except document flags, so every
-- legacy row stays valid and no backfill can fail):
--   identity/family: b_form_no, father_cnic, mother_name,
--     mother_cnic, father_occupation, guardian_name,
--     guardian_relation, guardian_cnic, family_no
--   addresses/contact: present_address, permanent_address, district,
--     whatsapp_no
--   previous education: previous_education, previous_institution,
--     previous_duration, desired_class
--   office use: admission_fee, monthly_fee (rupee rates recorded on
--     the form; actual collection still rides fees/invoices)
--   documents received: doc_father_cnic_received,
--     doc_b_form_received, doc_previous_certificate_received
--     (three booleans rather than JSONB: typed, queryable, and each
--     prints as its own tick box; default false = not received)
--
-- Address mapping: the legacy students.address column is retained
-- and mirrored by the client as the present address, so older
-- screens/clients keep reading a sensible value. present_address is
-- the admission-form field; permanent_address is separate.
--
-- tenant_settings.admission_rules: tenant-editable sharait text
-- (NULL = app default). Existing tenant_settings RLS already gives
-- member read / tenant-admin write (004), so no policy change.
--
-- Students RLS is row-level (007 select/insert/update policies,
-- 069 guardian select) — new columns inherit it unchanged; no RLS
-- change is needed or made. CNIC/B-form values are stored as
-- entered (client formats 13-digit values as 5-7-1 and validates
-- loosely); no CHECK constraint, so legacy numbers never reject.
--
-- Sync: students ride sync_apply, which builds its writable column
-- list from information_schema (068) — new columns flow with no RPC
-- change. Old clients omit them (update writes only payload keys,
-- so values are never nulled by an old client); new clients talking
-- to a pre-071 server have the unknown keys ignored by the same
-- intersection. Local Drift stores students as a JSON envelope, so
-- no local schema migration is needed either.
--
-- This migration does not touch any function grants (065/066
-- posture preserved).
--
-- Idempotent: ADD COLUMN IF NOT EXISTS / ON CONFLICT DO NOTHING.
-- Safe to re-run.
-- ═══════════════════════════════════════════════════════════════════

-- ── students: admission record fields ────────────────────────────
ALTER TABLE public.students
  ADD COLUMN IF NOT EXISTS b_form_no TEXT,
  ADD COLUMN IF NOT EXISTS father_cnic TEXT,
  ADD COLUMN IF NOT EXISTS mother_name TEXT,
  ADD COLUMN IF NOT EXISTS mother_cnic TEXT,
  ADD COLUMN IF NOT EXISTS father_occupation TEXT,
  ADD COLUMN IF NOT EXISTS guardian_name TEXT,
  ADD COLUMN IF NOT EXISTS guardian_relation TEXT,
  ADD COLUMN IF NOT EXISTS guardian_cnic TEXT,
  ADD COLUMN IF NOT EXISTS present_address TEXT,
  ADD COLUMN IF NOT EXISTS permanent_address TEXT,
  ADD COLUMN IF NOT EXISTS district TEXT,
  ADD COLUMN IF NOT EXISTS whatsapp_no TEXT,
  ADD COLUMN IF NOT EXISTS previous_education TEXT,
  ADD COLUMN IF NOT EXISTS previous_institution TEXT,
  ADD COLUMN IF NOT EXISTS previous_duration TEXT,
  ADD COLUMN IF NOT EXISTS desired_class TEXT,
  ADD COLUMN IF NOT EXISTS family_no TEXT,
  ADD COLUMN IF NOT EXISTS admission_fee NUMERIC(12,2),
  ADD COLUMN IF NOT EXISTS monthly_fee NUMERIC(12,2),
  ADD COLUMN IF NOT EXISTS doc_father_cnic_received BOOLEAN NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS doc_b_form_received BOOLEAN NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS doc_previous_certificate_received BOOLEAN NOT NULL DEFAULT false;

COMMENT ON COLUMN public.students.b_form_no IS
  '071: B-form / child registration number, stored as entered.';
COMMENT ON COLUMN public.students.father_cnic IS
  '071: father CNIC, stored as entered (client formats 5-7-1).';
COMMENT ON COLUMN public.students.mother_name IS
  '071: mother name from the admission form.';
COMMENT ON COLUMN public.students.mother_cnic IS
  '071: mother CNIC, stored as entered.';
COMMENT ON COLUMN public.students.father_occupation IS
  '071: father occupation (والد کا پیشہ).';
COMMENT ON COLUMN public.students.guardian_name IS
  '071: guardian (سرپرست) name when different from the father.';
COMMENT ON COLUMN public.students.guardian_relation IS
  '071: guardian relationship to the student.';
COMMENT ON COLUMN public.students.guardian_cnic IS
  '071: guardian CNIC, stored as entered.';
COMMENT ON COLUMN public.students.present_address IS
  '071: present address (موجودہ پتہ); legacy address mirrors this.';
COMMENT ON COLUMN public.students.permanent_address IS
  '071: permanent address (مستقل پتہ).';
COMMENT ON COLUMN public.students.district IS
  '071: district (ضلع) — Wifaq exam admission form field.';
COMMENT ON COLUMN public.students.whatsapp_no IS
  '071: guardian WhatsApp number when different from phone.';
COMMENT ON COLUMN public.students.previous_education IS
  '071: previous education (قاعدہ/ناظرہ/حفظ پارے/علوم اسلامیہ درجہ).';
COMMENT ON COLUMN public.students.previous_institution IS
  '071: previous madrasa/institution name.';
COMMENT ON COLUMN public.students.previous_duration IS
  '071: duration studied at the previous institution.';
COMMENT ON COLUMN public.students.desired_class IS
  '071: class/darja sought at admission (مطلوبہ درجہ).';
COMMENT ON COLUMN public.students.family_no IS
  '071: family number (خاندان نمبر), office use.';
COMMENT ON COLUMN public.students.admission_fee IS
  '071: admission fee rate recorded on the form (rupees).';
COMMENT ON COLUMN public.students.monthly_fee IS
  '071: monthly fee rate recorded on the form (rupees).';
COMMENT ON COLUMN public.students.doc_father_cnic_received IS
  '071: father CNIC copy received (documents checklist).';
COMMENT ON COLUMN public.students.doc_b_form_received IS
  '071: B-form copy received (documents checklist).';
COMMENT ON COLUMN public.students.doc_previous_certificate_received IS
  '071: previous institution certificate received (checklist).';

-- ── tenant_settings: editable sharait text ───────────────────────
ALTER TABLE public.tenant_settings
  ADD COLUMN IF NOT EXISTS admission_rules TEXT;

COMMENT ON COLUMN public.tenant_settings.admission_rules IS
  '071: tenant-editable admission sharait/hidayat text, one rule '
  'per line; NULL = app default. Member read / tenant-admin write '
  'under the existing tenant_settings RLS (004).';

-- ── ledger ───────────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version)
VALUES ('071_admission_fields')
ON CONFLICT DO NOTHING;
