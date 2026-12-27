-- ═══════════════════════════════════════════════════════════════════
-- 089_wave_g_platform_config.sql — Wave G: per-platform update URLs
-- (deep audit 2026-12-14, Area 6 NEW-H1). Apply AFTER 088.
-- Idempotent; safe to re-run. Apply on staging first, then prod,
-- BEFORE shipping a client that reads the new columns (the client
-- also retries with legacy columns if 089 is not applied yet, so
-- either order keeps the update check alive).
--
-- Problem: platform_config had ONE row with ONE download_url for all
-- platforms. Pointing it at the Windows .exe sent Android users
-- (including forced-update-gated users) to an installer they cannot
-- use, and vice versa for a direct .apk link — a brick by config.
--
-- Fix: download_url_android / download_url_windows columns. The
-- legacy download_url column is KEPT as a fallback (a platform-
-- neutral URL such as the releases page); the client only falls
-- back to it when it is usable on the current platform, and shows
-- an honest "no link for this device yet" state otherwise.
--
-- Deliberately NOT backfilled from download_url: the existing value
-- may be a single-platform installer, and copying it into both
-- columns would re-create the wrong-platform bug. Release process
-- (docs/DEPLOYMENT.md §6) sets each column explicitly per release.
--
-- Posture preserved: RLS unchanged (public SELECT for the pre-login
-- update check, platform-admin-only writes — migration 018). The
-- table-level GRANT SELECT to anon/authenticated already covers the
-- new columns. No new functions, so no new definer surface.
-- ═══════════════════════════════════════════════════════════════════

BEGIN;

ALTER TABLE public.platform_config
  ADD COLUMN IF NOT EXISTS download_url_android TEXT,
  ADD COLUMN IF NOT EXISTS download_url_windows TEXT;

-- https-only guard on the new columns: a compromised or mistyped row
-- must not hand every device an intent:/market:/javascript: URI.
-- (The client enforces the same rule; this is defence in depth.
-- The legacy column is left unconstrained so existing rows can
-- never fail this migration.)
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'platform_config_download_url_android_https'
      AND conrelid = 'public.platform_config'::regclass
  ) THEN
    ALTER TABLE public.platform_config
      ADD CONSTRAINT platform_config_download_url_android_https
      CHECK (download_url_android IS NULL
             OR download_url_android LIKE 'https://%');
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'platform_config_download_url_windows_https'
      AND conrelid = 'public.platform_config'::regclass
  ) THEN
    ALTER TABLE public.platform_config
      ADD CONSTRAINT platform_config_download_url_windows_https
      CHECK (download_url_windows IS NULL
             OR download_url_windows LIKE 'https://%');
  END IF;
END $$;

COMMENT ON COLUMN public.platform_config.download_url_android IS
  '089 (NEW-H1): Android update download URL (direct .apk for in-app '
  'install, or a neutral releases page). NULL = fall back to legacy '
  'download_url only if usable on Android, else honest no-link state.';
COMMENT ON COLUMN public.platform_config.download_url_windows IS
  '089 (NEW-H1): Windows update download URL (.exe installer). '
  'NULL = fall back to legacy download_url only if usable on '
  'Windows, else honest no-link state.';
COMMENT ON COLUMN public.platform_config.download_url IS
  'Legacy single download URL (018). Since 089 it is only a '
  'platform-neutral fallback (e.g. releases page); per-platform '
  'columns take precedence and a wrong-platform installer here is '
  'never offered.';

-- ── ledger ───────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version)
VALUES ('089_wave_g_platform_config')
ON CONFLICT DO NOTHING;

COMMIT;
