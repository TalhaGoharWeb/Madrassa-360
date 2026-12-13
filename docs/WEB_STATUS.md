# Web status — NOT a supported target (owner decision pending)

Deep audit 2026-12-13, Area 6: WIN-C1 (Critical), WIN-H4 (High),
web Medium/Low items. **No web build, web CI job, or web hosting
exists, and none was added in Wave D** — building web is an owner
decision (effort M–L + hosting), not a bug fix. This file is the
precise blocker list so that decision is informed. Counts verified
in code 2026-12-14 (Wave D).

## Compile blockers (WIN-C1)
- Drift native FFI is imported unconditionally
  (`package:drift/native.dart` in `lib/data/local/database_provider.dart`,
  `lib/core/backup/backup_service.dart`); zero conditional imports in
  `lib/`. `flutter build web` fails at compile. A web target needs a
  conditional-import split + Drift Wasm (`drift/wasm.dart`, sqlite3
  wasm + worker assets) or a server-only data layer.
- `dart:io` is imported by 25 files under `lib/` (database, backup,
  logger, wipe, uploads, reports…). Every one needs a web-safe path
  or a conditional import.

## Runtime blockers (WIN-H4) — after it compiles
- `path_provider` has no web implementation; 12 call sites
  (`getApplicationSupportDirectory` / `getApplicationDocumentsDirectory`
  / temp) would throw `MissingPluginException` at bootstrap.
- Picked-file handling uses `File(xfile.path)` / `FileImage(File(path))`
  (staff photo, student photo, madrasa logo). On web `xfile.path` is a
  blob URL, not a filesystem path — these break; bytes-based handling
  (`readAsBytes`) is required.
- Platform guards: raw `Platform.*` sites are now all `kIsWeb`-first
  (push channel, QR camera gate — Wave D), so they would not crash
  web, but the features behind them are absent (below).

## Feature gaps on web (Medium/Low, document-only)
- QR attendance camera is gated off on web
  (`qr_attendance_screen.dart`: Android/iOS/macOS only) although
  `mobile_scanner` supports web; manual entry would be the fallback.
- Push notifications: no service worker / FCM web setup;
  `PushChannel.supportsPlatform()` returns false on web.
- Desktop-web UX gates assume native desktop (window chrome, exit
  confirmation, Ctrl+K) — need a web pass.
- `web/` is the stock Flutter scaffold: default `index.html`,
  `manifest.json` (stock PWA names/icons), hash URLs (no
  `usePathUrlStrategy`), no deep-link routing for
  `/auth/callback`.
- `assets/.env` ships to the browser in a web build. It contains
  only the Supabase URL + **anon** key (public by design; RLS is the
  boundary) — never put a service-role key there. This is acceptable
  for web, but must stay anon-only forever.

## What a web project would need (owner decision)
1. Conditional-import data layer + Drift Wasm (or online-only mode).
2. `dart:io` / `path_provider` / `File(path)` removal or web shims.
3. Web auth callback page + Supabase redirect allowlist entry,
   path URL strategy + hosting rewrites.
4. PWA manifest/branding, service worker (push), QR camera enable.
5. A web compile-check CI job — added only when it can honestly pass.
