-- ═══════════════════════════════════════════════════════════════
-- Madrasa-360 SaaS — Migration 060: users.manage permission decision
-- (REG-P2-051 / D-TODO-003)
--
-- DECISION — `users.manage` is REJECTED as a grantable permission code.
-- The canonical RBAC model is the fine-grained dotted set
--   users.view / users.create / users.update / users.deactivate
-- and plan §1A's `users.manage` is superseded by it. Reasons:
--
--   1. Exact-match enforcement. `user_effective_permission()` and
--      `tenant_has_permission()` (020) resolve grants with
--      `p.code = p_code` — exact string equality, no wildcard or
--      expansion semantics. A coarse `users.manage` code would only
--      authorize a check site that asked for it by name, and no check
--      site does: the 027 user_accounts RLS policies, the Dart client
--      (`lib/core/constants/app_permissions.dart`), and the
--      manage-users Edge Function all ask for the granular codes.
--      Seeding `users.manage` would therefore create a SECOND grant
--      path that grants nothing anywhere — or, if expansion semantics
--      were bolted onto 020 to make it mean something, a second,
--      overlapping authorisation model. That dual-path disagreement
--      is exactly what this issue reports.
--   2. The granular set already covers the whole surface. All four
--      codes are seeded in 005 (with Urdu labels in 019), granted to
--      the owner/admin templates, and enforced in the 027 policies
--      (users.create INSERT, users.update UPDATE, users.deactivate
--      DELETE). Nothing in user management needs a fifth code.
--   3. Least privilege. A single `users.manage` grant would bundle
--      create + update + deactivate, so a tenant admin could no
--      longer grant "may correct user details" without also granting
--      "may create confirmed auth accounts". The granular codes keep
--      that separation (notably: users.view alone must never mint
--      accounts — see manage-users SEC-C4b).
--
-- What this migration DOES (file only; the granular codes are the
-- design, this file only guarantees them):
--   * Idempotently (re)seeds the four canonical users.* codes with
--     their 005 values + 019 Urdu labels, so any database whose 005 /
--     019 seed was partial still ends up with the full set.
--   * Fail-loud: raises if any of the four codes is missing or
--     missing its Urdu label after the seed (019 pattern).
--   * Records this decision on public.user_accounts (the table whose
--     027 TODO named the code), preserving 027's table comment and
--     appending the verdict, so the TODO cannot be re-opened by a
--     later reader who finds plan §1A.
--
-- No policy or function changes: the 027 policies already enforce the
-- granular codes, and no code path asks for `users.manage`.
--
-- Idempotent: INSERT ... ON CONFLICT DO NOTHING / UPDATE ... WHERE
-- code = ... / fail-loud DO block. Safe to re-run.
-- ═══════════════════════════════════════════════════════════════


-- ── (a) idempotent seed of the four canonical users.* codes ─────
-- 005 values (name/module/description) + 019 values (Urdu labels).
-- ON CONFLICT DO NOTHING keeps live rows untouched; the UPDATE below
-- only fills labels a partial seed may have missed.
INSERT INTO public.permissions
  (code, name, module, description, label_urdu, category_urdu, sort_order)
VALUES
  ('users.view',       'View Users',       'users', 'Read user accounts',     'صارفین دیکھنا',              'صارفین', 1),
  ('users.create',     'Create Users',     'users', 'Create user accounts',   'نیا صارف بنانا',             'صارفین', 2),
  ('users.update',     'Update Users',     'users', 'Modify user accounts',   'صارف کی معلومات درست کرنا', 'صارفین', 3),
  ('users.deactivate', 'Deactivate Users', 'users', 'Deactivate user accounts','صارف غیر فعال کرنا',        'صارفین', 4)
ON CONFLICT (code) DO NOTHING;

-- Backfill labels for rows a partial 005/019 seed left unlabeled.
-- (019's backfill already did this for codes it knew; this covers a
-- database where 019 ran before a code existed.)
UPDATE public.permissions AS p
   SET label_urdu    = v.label_urdu,
       category_urdu = v.category_urdu,
       sort_order    = v.sort_order
  FROM (VALUES
    ('users.view',       'صارفین دیکھنا',              'صارفین', 1),
    ('users.create',     'نیا صارف بنانا',             'صارفین', 2),
    ('users.update',     'صارف کی معلومات درست کرنا', 'صارفین', 3),
    ('users.deactivate', 'صارف غیر فعال کرنا',         'صارفین', 4)
  ) AS v(code, label_urdu, category_urdu, sort_order)
 WHERE p.code = v.code
   AND (p.label_urdu IS NULL OR p.category_urdu IS NULL OR p.sort_order IS NULL);

-- Fail-loud: all four canonical codes must exist with Urdu labels.
DO $$
DECLARE
  v_missing INT;
BEGIN
  SELECT COUNT(*) INTO v_missing
    FROM public.permissions
   WHERE code IN ('users.view', 'users.create', 'users.update', 'users.deactivate')
     AND label_urdu IS NULL;
  IF v_missing > 0 THEN
    RAISE EXCEPTION '060 FAIL-LOUD: % canonical users.* code(s) missing label_urdu after seed', v_missing;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.permissions WHERE code = 'users.view')
     OR NOT EXISTS (SELECT 1 FROM public.permissions WHERE code = 'users.create')
     OR NOT EXISTS (SELECT 1 FROM public.permissions WHERE code = 'users.update')
     OR NOT EXISTS (SELECT 1 FROM public.permissions WHERE code = 'users.deactivate') THEN
    RAISE EXCEPTION '060 FAIL-LOUD: a canonical users.* permission code is missing';
  END IF;
END $$;


-- ── (b) record the decision on the table the 027 TODO named ─────
-- 027's comment text is preserved verbatim; the 060 verdict is
-- appended so the TODO is closed in the schema itself, not just in
-- the audit tracker.
COMMENT ON TABLE public.user_accounts IS
  '027: admin-managed system users (metadata only; auth lives in auth.users). '
  'Matches lib/data/models/user_account.dart. '
  '060 (REG-P2-051): plan §1A permission code ''users.manage'' REJECTED — '
  'not seeded, not grantable. Canonical codes are the fine-grained '
  'users.view / users.create / users.update / users.deactivate (seeded in '
  '005, labelled in 019, enforced in the 027 policies); 020 resolves '
  'grants by exact code match, so a coarse code would be a second, '
  'non-functional grant path.';


-- ── ledger ───────────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version) VALUES ('060_users_manage_decision')
ON CONFLICT DO NOTHING;
