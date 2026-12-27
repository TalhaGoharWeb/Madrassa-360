-- ═══════════════════════════════════════════════════════════════════
-- 088_wave_g_scale.sql — Wave G: scale (deep audit 2026-12-14,
-- Area 3, NEW-H1).
--
-- fee_status_by_student (082), fee_paid_totals_by_student and
-- outstanding_fee_ids (085) return TABLE(...): PostgREST's
-- max-rows cap (Supabase default 1,000) silently truncates the
-- response and the client sent no Range — fee chips vanish past
-- 1,000 students and the dues list truncates. This migration
-- converts all three to a single JSONB value
-- ({"rows": [...]}) — one scalar row, so the row cap cannot
-- truncate it at any roster size.
--
-- Semantics, permissions, guardian checks, SECURITY mode and
-- search_path are preserved EXACTLY from 082/085; only the
-- return shape changes. Money truth unchanged: dues are
-- amount_due - amount_paid, soft-deleted rows excluded, live
-- fees has no status column (082 lesson — status derived here
-- exactly as before, incl. CURRENT_DATE).
--
-- Changing a return type cannot be done with CREATE OR REPLACE,
-- so each function is DROPped and re-CREATEd; the DROP removes
-- the ACL, therefore REVOKE PUBLIC/anon + GRANT authenticated,
-- service_role are re-asserted in this file for every function
-- (Wave E redefinition guard: definer functions in >= 087 must
-- revoke anon in the same file or earlier — same file here).
-- 065/066 posture preserved: no oracle function is touched.
--
-- APPLY ORDER: after 087. The Wave-G client parses BOTH shapes
-- (legacy TABLE list and new {"rows": [...]}) so it is safe to
-- ship the client before applying this file; older clients
-- expect the TABLE list, so apply this file only together with
-- (or after) the Wave-G client rollout.
-- Idempotent: DROP IF EXISTS + CREATE, schema_migrations
-- ON CONFLICT DO NOTHING; re-running recreates the same bodies.
-- ═══════════════════════════════════════════════════════════════════

BEGIN;

-- ── 1. Worst fee status per student (082 body, JSONB return) ────
-- SECURITY INVOKER as in 082: RLS on fees is the enforcement
-- point exactly as for the direct select it replaced.
DROP FUNCTION IF EXISTS public.fee_status_by_student(UUID);
CREATE FUNCTION public.fee_status_by_student(
  p_tenant_id UUID
)
RETURNS JSONB
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public
AS $$
  SELECT jsonb_build_object(
    'rows',
    COALESCE(
      (SELECT jsonb_agg(
                jsonb_build_object(
                  'student_id', d.student_id,
                  'status', d.status)
                ORDER BY d.student_id)
         FROM (
           SELECT DISTINCT ON (x.student_id) x.student_id, x.status
             FROM (
               SELECT f.student_id,
                      CASE
                        WHEN f.amount_paid >= f.amount_due THEN 'paid'
                        WHEN f.due_date IS NOT NULL
                             AND f.due_date < CURRENT_DATE THEN 'past_due'
                        WHEN f.amount_paid > 0 THEN 'partial'
                        ELSE 'pending'
                      END AS status
                 FROM public.fees f
                WHERE f.tenant_id = p_tenant_id
                  AND f.deleted_at IS NULL
             ) x
            ORDER BY x.student_id,
                     CASE x.status
                       WHEN 'past_due' THEN 4
                       WHEN 'partial' THEN 3
                       WHEN 'pending' THEN 2
                       ELSE 1
                     END DESC
         ) d),
      '[]'::jsonb)
  );
$$;

REVOKE ALL ON FUNCTION public.fee_status_by_student(UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.fee_status_by_student(UUID) FROM anon;
GRANT EXECUTE ON FUNCTION public.fee_status_by_student(UUID)
  TO authenticated, service_role;

-- ── 2. Paid totals per student (085 body, JSONB return) ─────────
DROP FUNCTION IF EXISTS
  public.fee_paid_totals_by_student(UUID, UUID[]);
CREATE FUNCTION public.fee_paid_totals_by_student(
  p_tenant_id UUID,
  p_student_ids UUID[]
)
RETURNS JSONB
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
    RETURN jsonb_build_object('rows', '[]'::jsonb);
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
  RETURN jsonb_build_object(
    'rows',
    COALESCE(
      (SELECT jsonb_agg(
                jsonb_build_object(
                  'student_id', t.student_id,
                  'total_paid', t.total_paid)
                ORDER BY t.student_id)
         FROM (
           SELECT f.student_id,
                  COALESCE(SUM(f.amount_paid), 0) AS total_paid
             FROM public.fees f
            WHERE f.tenant_id = p_tenant_id
              AND f.deleted_at IS NULL
              AND f.student_id = ANY (p_student_ids)
            GROUP BY f.student_id
         ) t),
      '[]'::jsonb)
  );
END;
$$;

REVOKE ALL ON FUNCTION
  public.fee_paid_totals_by_student(UUID, UUID[]) FROM PUBLIC;
REVOKE ALL ON FUNCTION
  public.fee_paid_totals_by_student(UUID, UUID[]) FROM anon;
GRANT EXECUTE ON FUNCTION
  public.fee_paid_totals_by_student(UUID, UUID[])
  TO authenticated, service_role;

-- ── 3. Outstanding fee ids (085 body, JSONB return) ─────────────
-- amount_paid < amount_due is not expressible in PostgREST and
-- live fees has no status column to filter on (082 lesson).
DROP FUNCTION IF EXISTS public.outstanding_fee_ids(UUID);
CREATE FUNCTION public.outstanding_fee_ids(
  p_tenant_id UUID
)
RETURNS JSONB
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
  RETURN jsonb_build_object(
    'rows',
    COALESCE(
      (SELECT jsonb_agg(
                jsonb_build_object('fee_id', t.id)
                ORDER BY t.due_date, t.id)
         FROM (
           SELECT f.id, f.due_date
             FROM public.fees f
            WHERE f.tenant_id = p_tenant_id
              AND f.deleted_at IS NULL
              AND f.amount_paid < f.amount_due
         ) t),
      '[]'::jsonb)
  );
END;
$$;

REVOKE ALL ON FUNCTION public.outstanding_fee_ids(UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.outstanding_fee_ids(UUID) FROM anon;
GRANT EXECUTE ON FUNCTION public.outstanding_fee_ids(UUID)
  TO authenticated, service_role;

-- ── ledger ───────────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version)
VALUES ('088_wave_g_scale')
ON CONFLICT DO NOTHING;

COMMIT;
