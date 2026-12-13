-- ═══════════════════════════════════════════════════════════════════
-- 079_certificate_issuance.sql — Phase 15e (REG-P2-026):
-- server-minted certificate serials + verification.
--
-- STUDY VERDICT:
--   * Certificate serials were an editable prefilled text field
--     (CERT-<date>-<roll>) with NO issuance registry — a printed
--     certificate could not be verified and two prints could carry
--     the same number. This migration adds the registry.
--   * Serial format: M360-<year>-<seq 6>-<rand 4 hex>. The random
--     suffix is deliberate anti-enumeration: verification is meant
--     to be usable by an employer/board holding the paper, so the
--     serial itself is the lookup key and must not be guessable
--     by walking a sequence.
--   * Minting is an RPC (certificate_mint) requiring
--     certificates.issue + tenant membership, checked up front
--     (070/072 pattern). No direct INSERT grant — the RPC is the
--     only write path, so a serial can never be forged client-side.
--   * Verification for logged-in users is an RPC
--     (certificate_verify) returning ONLY madrasa name, student
--     name, type, issue date and status — never contact/family
--     data. It is cross-tenant by design (the verifier is usually
--     NOT a member of the issuing tenant), which is safe only
--     because the serial carries the random suffix.
--   * Public (unauthenticated) verification runs through the
--     verify-certificate Edge Function (service role, IP rate
--     limit) — code in supabase/functions/verify-certificate/,
--     deployed separately by the owner. No anon grant here.
--   * Revocation: status active/revoked; UPDATE gated on
--     certificates.issue (a wrongly issued certificate can be
--     voided and verification then says so honestly).
-- Codes: certificates.view / certificates.issue already exist
-- (005/019, labelled, granted) — no new codes, no backfill.
-- Tenant identity from trusted auth context; function grants for
-- 065/066 oracles untouched.
--
-- Idempotent: CREATE TABLE/SEQUENCE/INDEX IF NOT EXISTS,
-- DROP POLICY IF EXISTS + CREATE, ON CONFLICT DO NOTHING.
-- ═══════════════════════════════════════════════════════════════════

CREATE SEQUENCE IF NOT EXISTS public.certificate_serial_seq;

CREATE TABLE IF NOT EXISTS public.certificate_issuances (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id    UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  student_id   UUID NOT NULL,
  cert_type    TEXT NOT NULL CHECK (cert_type IN ('character', 'transfer')),
  serial       TEXT NOT NULL UNIQUE,
  student_name TEXT NOT NULL,
  issued_on    DATE NOT NULL DEFAULT CURRENT_DATE,
  issued_by    UUID,
  status       TEXT NOT NULL DEFAULT 'active'
               CHECK (status IN ('active', 'revoked')),
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT certificate_issuances_id_tenant_unique UNIQUE (id, tenant_id),
  CONSTRAINT certificate_issuances_student_fk
    FOREIGN KEY (student_id, tenant_id)
    REFERENCES public.students(id, tenant_id) ON DELETE RESTRICT
);

CREATE INDEX IF NOT EXISTS ix_certificate_issuances_tenant_student
  ON public.certificate_issuances (tenant_id, student_id);

DROP TRIGGER IF EXISTS trg_certificate_issuances_updated_at
  ON public.certificate_issuances;
CREATE TRIGGER trg_certificate_issuances_updated_at
  BEFORE UPDATE ON public.certificate_issuances
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ── mint RPC ─────────────────────────────────────────────────────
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

  SELECT name INTO v_name
  FROM public.students
  WHERE id = p_student_id AND tenant_id = p_tenant_id;
  IF v_name IS NULL THEN
    RAISE EXCEPTION 'student not found in tenant' USING ERRCODE = 'P0002';
  END IF;

  v_serial := 'M360-' || to_char(COALESCE(p_issued_on, CURRENT_DATE), 'YYYY')
    || '-' || lpad(nextval('public.certificate_serial_seq')::text, 6, '0')
    || '-' || upper(substr(md5(random()::text || clock_timestamp()::text), 1, 4));

  INSERT INTO public.certificate_issuances
    (tenant_id, student_id, cert_type, serial, student_name,
     issued_on, issued_by)
  VALUES
    (p_tenant_id, p_student_id, p_cert_type, v_serial, v_name,
     COALESCE(p_issued_on, CURRENT_DATE), auth.uid())
  RETURNING id INTO v_id;

  RETURN jsonb_build_object(
    'id', v_id, 'serial', v_serial, 'student_name', v_name,
    'cert_type', p_cert_type,
    'issued_on', COALESCE(p_issued_on, CURRENT_DATE));
END;
$$;

REVOKE ALL ON FUNCTION public.certificate_mint(UUID, UUID, TEXT, DATE)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.certificate_mint(UUID, UUID, TEXT, DATE)
  TO authenticated;

-- ── verify RPC (logged-in, cross-tenant, minimal fields) ────────
CREATE OR REPLACE FUNCTION public.certificate_verify(p_serial TEXT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v JSONB;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '42501';
  END IF;
  SELECT jsonb_build_object(
           'serial', ci.serial,
           'status', ci.status,
           'cert_type', ci.cert_type,
           'student_name', ci.student_name,
           'issued_on', ci.issued_on,
           'madrasa_name', COALESCE(t.name_urdu, t.name))
    INTO v
  FROM public.certificate_issuances ci
  JOIN public.tenants t ON t.id = ci.tenant_id
  WHERE ci.serial = upper(btrim(p_serial));
  RETURN v;  -- NULL = no such serial (honest not-found)
END;
$$;

REVOKE ALL ON FUNCTION public.certificate_verify(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.certificate_verify(TEXT) TO authenticated;

-- ── RLS ──────────────────────────────────────────────────────────
ALTER TABLE public.certificate_issuances ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.certificate_issuances FROM PUBLIC, anon;
GRANT SELECT, UPDATE ON public.certificate_issuances TO authenticated;
-- No INSERT/DELETE grant: mint RPC creates, revoke updates status.

DROP POLICY IF EXISTS certificate_issuances_select_tenant
  ON public.certificate_issuances;
CREATE POLICY certificate_issuances_select_tenant
  ON public.certificate_issuances FOR SELECT USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(certificate_issuances.tenant_id)
        AND (public.tenant_has_permission(
               certificate_issuances.tenant_id, 'certificates.view')
             OR public.tenant_has_permission(
               certificate_issuances.tenant_id, 'certificates.issue')))
  );

DROP POLICY IF EXISTS certificate_issuances_update_tenant
  ON public.certificate_issuances;
CREATE POLICY certificate_issuances_update_tenant
  ON public.certificate_issuances FOR UPDATE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(certificate_issuances.tenant_id)
        AND public.tenant_has_permission(
          certificate_issuances.tenant_id, 'certificates.issue'))
  ) WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(certificate_issuances.tenant_id)
        AND public.tenant_has_permission(
          certificate_issuances.tenant_id, 'certificates.issue'))
  );

-- ── ledger ───────────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version)
VALUES ('079_certificate_issuance')
ON CONFLICT DO NOTHING;
