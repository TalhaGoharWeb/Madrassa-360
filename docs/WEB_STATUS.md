# Web status — DEPLOYED to Cloudflare Pages 2026-12-26 (owner «Bnaein»)

## Deploy state (2026-12-26)

- Built `flutter build web --release` at HEAD `5f3774a` with the real
  `assets/.env` (gitignored; Supabase URL + **publishable** key —
  the project's api-keys list has no legacy `anon` JWT, only
  `sb_publishable_…` + `sb_secret_…`; the publishable key is the
  public client key, RLS is the boundary). Bundle 49 MB, largest
  file `main.dart.js` 8.5 MB — every file under the Pages 25 MB cap.
- Cloudflare Pages project **`madrassa360-app`** created
  (account `e02080377…`), deployed via `deploy_pages.py` (Wrangler),
  48 files. Production: **https://madrassa360-app.pages.dev**
  (deployment `56e186b1.madrassa360-app.pages.dev`).
- Verified live by curl: `/` 200 with title «مدرسہ 360 — Madrassa
  360», `/auth/callback` 200 SPA fallback, `sqlite3.wasm` 200
  `application/wasm`, `main.dart.js`/`manifest.json`/
  `drift_worker.js` 200, COOP `same-origin` + COEP `credentialless`
  + nosniff + referrer-policy on every response.
- **Not verified**: real-browser boot/login/OPFS/QR/PWA — no browser
  in sandbox. Owner phone/PC browser pass still owed.
- Custom domain `app.madrassa360.com` added to the Pages project
  via API (status `initializing`, verification pending). DNS zone
  is **not** on Cloudflare (JabraHost) and a wildcard currently
  serves the WordPress main site at `app.madrassa360.com`. Owner
  must add at JabraHost DNS: **CNAME `app` →
  `madrassa360-app.pages.dev`** (overrides the wildcard for `app`
  only). Domain is NOT live until that record exists and Pages
  verification + certificate complete.
- Supabase redirect allowlist still owed by owner (Dashboard →
  Authentication → URL Configuration → Redirect URLs):
  `https://app.madrassa360.com/auth/callback` (and, for testing
  before DNS, `https://madrassa360-app.pages.dev/auth/callback`).
  Until then web password-recovery e-mails fall back to Site URL.

## Phase history (2026-12-26)

Web phase, worker C (branch `web-c`): the web shell, auth-callback
routing, a web compile-check CI job, and this document. The core/data
conditional-import split (Drift Wasm, `dart:io` removal) and the
screen-level web pass are parallel workers in the same phase — this
branch alone does **not** make `flutter build web` pass, because
`lib/core` + `lib/data` still import `dart:io` in 25 files here. The
CI job below is written to pass honestly once the three branches
merge; until then it will (correctly) fail on the unmerged tree.

## What worker C changed

- **Web shell** (`web/index.html`, `web/manifest.json`, icons,
  favicon): Urdu-first branding — title «مدرسہ 360 — Madrassa 360»,
  `lang="ur" dir="rtl"`, theme colour `#0F6B63`
  (`AppColors.primary`), PWA manifest (name Urdu + English,
  short_name «مدرسہ 360», standalone, orientation `any` so desktop
  windows are not portrait-locked), and 192/512 `any` + maskable
  icons generated from the existing `assets/images/app_logo.png`
  (maskable = logo at 68% on opaque `AppColors.background` mint,
  inside the maskable safe zone). `index.html` carries a pre-Flutter
  loading splash mirroring the in-app `SplashScreen` (flat primary
  green, logo at 192px, Urdu «لوڈ ہو رہا ہے…», system Nastaliq/Naskh
  font fallbacks — no bundled font in HTML) that removes itself on
  `flutter-first-frame`.
- **Path URLs** (`lib/main.dart` + `lib/url_strategy_web.dart` /
  `lib/url_strategy_stub.dart`): `usePathUrlStrategy()` via a
  conditional import (`dart.library.js_interop`), so native binaries
  never compile `flutter_web_plugins`. That package is an SDK
  package, already in the lockfile transitively; it is now declared
  as a direct SDK dependency in `pubspec.yaml` because the
  `depend_on_referenced_packages` lint (analyze must stay at zero,
  infos included) requires it. Lockfile diff: one line
  (`transitive` → `direct main`).
- **Auth callback route** (`/auth/callback`, in `lib/main.dart`):
  see "Password recovery on web" below. Unknown deep links land on
  `AuthGate` instead of Flutter's unknown-route error; a cold start
  on `/auth/callback` opens only the callback screen (no phantom
  `/auth` route underneath).
- **Desktop gates corrected for web** (`lib/main.dart`):
  `SelectionArea` now wraps the app on web at every width (desktop
  widths included — width-toggling the wrapper would remount the
  subtree on resize and lose half-typed forms; text selection is
  native browser behaviour anyway). The window-close exit listener
  is registered native-only (Flutter web never fires
  `onExitRequested`; pretending otherwise would be dead code).
  Portrait orientation lock is native-only. `WindowChrome` was
  already `kIsWeb`-gated; Ctrl+K / Cmd+K search
  (`app_shell.dart` `CallbackShortcuts`) is platform-agnostic and
  works in the browser (some browsers reserve Ctrl+K for the address
  bar — Cmd+K / the search button remain).
- **Hosting files** (`web/_headers`, `web/_redirects`): Cloudflare
  Pages COOP/COEP headers + SPA fallback; see "Headers decision".
- **CI** (`.github/workflows/ci.yaml`): new `web-compile` job
  mirroring `android-compile` exactly (pinned `ubuntu-24.04`,
  `FLUTTER_VERSION` env, dummy `assets/.env`,
  `flutter pub get --enforce-lockfile`, `build_runner`, then
  `flutter build web --release` — plain JS, not `--wasm`: the app
  does not need WasmGC and drift's `sqlite3.wasm` runs in its worker
  either way). A final step asserts `_headers`, `_redirects`,
  `manifest.json`, favicon and icons reached `build/web/`, so a
  silent shell drop fails CI instead of production deep links.
  Existing concurrency/timeout conventions unchanged.

## Password recovery on web — how it works, and its one caveat

`SupabaseService` already sets `detectSessionInUri: true`. In
supabase_flutter 2.18.4 that means `Supabase.initialize()` (inside
`_bootstrap()`, before `runApp`) reads the initial URL, awaits
`getSessionFromUrl` — exchanging the PKCE `?code=` for a session —
and strips the auth parameters from the address bar. Two
consequences the callback route is built around:

1. The `PASSWORD_RECOVERY` event fires **before** `AuthNotifier`
   exists to hear it (broadcast stream, no replay), and an exchange
   failure is reported only on that same unlistened stream. So
   `AuthCallbackScreen` decides from settled facts: the parameters
   captured from `Uri.base` before `initialize()` clears them, plus
   whether a session exists afterwards. Code + session ⇒ recovery
   mode is set and `AuthGate` shows set-new-password (the only
   code-carrying links in this app are recovery links — no OAuth,
   magic-link or sign-up confirmation flows exist). Code/error
   without a session ⇒ an honest Urdu error screen («یہ لنک کام نہیں
   کر رہا») with a button back to login, never a silent bounce.
   No parameters ⇒ straight to `AuthGate`.
2. `AuthGate` skips session restore when recovery mode is already
   set on mount — otherwise "remember me" off would sign the
   recovery session out before the password could be changed.
   Native cold starts never have the flag pre-set, so native
   behaviour is unchanged.

**PKCE caveat (tell users):** the code verifier lives in the browser
that *requested* the reset. Opening the e-mail link in a different
browser or device cannot exchange the code and lands on the Urdu
error screen above; the fix is to request a fresh link from the
browser that will open it. This is inherent to PKCE, not a bug.

### Still required before web recovery works end-to-end

1. **Code (lib/data — not this branch):**
   `passwordResetRedirectTo()` in
   `lib/data/repositories/auth_repository.dart` currently returns
   `https://madrassa360.com/auth/callback` for web — that is the
   WordPress apex, not the app. It must return
   `https://app.madrassa360.com/auth/callback`, or better
   `Uri.base.origin + '/auth/callback'` on web so localhost
   development works with the same code. Until this changes, reset
   e-mails requested from the web app land on the WordPress site.
2. **Supabase redirect allowlist** (Dashboard → Authentication →
   URL Configuration → Redirect URLs). Add exactly:
   - `https://app.madrassa360.com/auth/callback` (production web)
   - `http://localhost:8080/auth/callback` (local dev; match the
     `--web-port` you actually use, or the wildcard form
     `http://localhost:*/auth/callback` if the dashboard accepts it)
   Keep the existing entries: `https://madrassa360.com/auth/callback`
   (Android App Link) and `io.supabase.madrasa360://login-callback`
   (Windows/macOS/Linux/iOS custom scheme). Anything not allowlisted
   silently falls back to the project's Site URL.

## Headers decision (COOP/COEP) — evidence

Drift 2.36 web storage, in preference order (`WasmStorageImplementation`
in the drift package; https://drift.simonbinder.eu/platforms/web/):

| Implementation | Needs | Where it runs |
| --- | --- | --- |
| `opfsShared` | OPFS + shared worker spawning a dedicated worker | Firefox today (Chrome/Safari lack nested workers in shared workers) |
| `opfsLocks` | OPFS + `SharedArrayBuffer`/`Atomics` ⇒ **cross-origin isolation** | Chrome/Edge/Safari **only with COOP+COEP headers** |
| `sharedIndexedDb` | IndexedDB + shared worker | Fallback, no headers needed |
| `unsafeIndexedDb` | IndexedDB only | Last resort; multi-tab races possible |
| `inMemory` | — | Nothing persists |

Drift's docs accept `Cross-Origin-Embedder-Policy: require-corp`
**or** `credentialless` (with `Cross-Origin-Opener-Policy:
same-origin`). `web/_headers` ships **`credentialless`**: it gives
cross-origin isolation in Chromium/Firefox without `require-corp`'s
breakage of cross-origin tenant logos/photos that send no
`Cross-Origin-Resource-Policy` header. Browsers without
`credentialless` support ignore it and drift falls back to IndexedDB
storage — slower, still correct, still persistent. Without any
headers the app also works (IndexedDB path); the headers buy the
fast, multi-tab-safe OPFS path on Chrome/Edge. COOP `same-origin`
also severs `window.opener` for popups — the app has no OAuth
popups (e-mail/password only), so nothing depends on it; revisit if
OAuth sign-in is ever added. `sqlite3.wasm` must be served as
`Content-Type: application/wasm` (Cloudflare Pages does this by
extension; verify after first deploy).

## Hosting — Cloudflare Pages (free), app.madrassa360.com

Suggested production home: **https://app.madrassa360.com** on
Cloudflare Pages (free tier is ample for a static Flutter build).
`web/_headers` and `web/_redirects` are copied into `build/web/` by
`flutter build web`, so no dashboard header/redirect config is
needed. Steps:

1. Build with the real `assets/.env` in place (see below):
   `flutter build web --release`
2. Deploy the output. Cloudflare Pages' build image has no Flutter,
   so either direct-upload `build/web/` in the dashboard, or
   `wrangler pages deploy build/web --project-name madrassa360-app`
   from a machine/CI with Flutter. (Do not point Pages' git build
   at this repo expecting it to compile Flutter.)
3. Pages project → Custom domains → add `app.madrassa360.com`. If
   the domain's DNS is not on Cloudflare, add the CNAME Pages shows
   (`app` → `<project>.pages.dev`) at the current DNS host.
4. Verify after deploy: `/auth/callback` deep link serves the app
   (SPA fallback), response headers carry COOP/COEP,
   `sqlite3.wasm` is `application/wasm`, and a password-reset
   round-trip from the same browser reaches set-new-password.
5. Any other static host works too if it provides the same three
   things: SPA rewrite of unknown paths to `index.html`, the
   COOP/COEP headers above, and `application/wasm` for `.wasm`.

Local development with isolation headers (drift docs):
`flutter run -d chrome --web-port=8080 --web-header=Cross-Origin-Opener-Policy=same-origin --web-header=Cross-Origin-Embedder-Policy=credentialless`

## assets/.env on web — anon-only, and missing-file behaviour

Verified: `assets/.env` is gitignored and absent from this worktree;
`assets/.env.example` (and the repo-root `.env.example`) define
exactly two keys — `SUPABASE_URL` and `SUPABASE_ANON_KEY`. In a web
build the file ships to the browser, which is acceptable **only**
because the anon/publishable key is public by design and Row Level
Security is the real boundary. A service-role key must never be put
there, on any platform.

`SupabaseService.init()` loads `assets/.env` via flutter_dotenv and
throws a descriptive `StateError` naming the missing key;
`main()` catches bootstrap failures and shows the honest Urdu
`CrashScreen`. A wholly missing `.env` fails the same way (dotenv
load throws). So a web build without `.env` compiles and deploys
fine, then shows the crash screen with the reason — it never runs
half-configured. CI uses a dummy `.env` for compile checks only.

Session storage note: on web, `flutter_secure_storage` is backed by
`localStorage` (WebCrypto-encrypted values, key also in
`localStorage`) — there is no browser equivalent of the native
Keychain/Credential Vault. Treat XSS as session theft on web: the
app must never render untrusted HTML, and the COOP/COEP +
`nosniff` headers in `web/_headers` are part of that posture.

## Remaining gaps (honest list)

- **Merged phase verified 2026-12-26**: core/data conditional
  splits + Drift Wasm (`web/sqlite3.wasm`, `web/drift_worker.js`,
  provenance `tool/web_assets.md`) + screen bytes fixes merged;
  `flutter build web --release` succeeds locally (main.dart.js
  8.5 MB, build/web 49 MB incl. CanvasKit), analyze zero. Real
  browser boot/login/OPFS-wipe pass still owed (no browser in
  sandbox); the `web-compile` CI job guards compile on push.
- **`passwordResetRedirectTo` web URL** now returns
  `<origin>/auth/callback` (screens worker); the **Supabase
  allowlist** entries remain owner dashboard steps. Web recovery
  is not end-to-end until the allowlist is done.
- **QR attendance camera** is enabled on web (mobile_scanner web:
  getUserMedia, BarcodeDetector, zxing-wasm CDN fallback for
  non-Chrome); needs https/localhost + camera permission, manual
  entry remains the fallback.
- **Push notifications**: no service worker / FCM web setup;
  `PushChannel.supportsPlatform()` returns false on web. (Flutter's
  own PWA service worker still caches the app shell for
  install/offline launch; update behaviour is the default
  cache-first worker — users get new builds on reload after the
  worker updates, helped by the `no-cache` entry files in
  `_headers`.)
- **Browser back at a shell root** hits the shell's `PopScope`
  exit confirmation («ایپ بند کریں؟») instead of navigating back —
  native-app behaviour transplanted to the browser; the screens
  worker owns deciding the web behaviour. Tab close cannot be
  intercepted at all (see exit-listener note above).
- **PWA install** is configured (manifest/icons) but untested on a
  real device/browser; Safari `credentialless` support decides
  whether iOS gets OPFS or the IndexedDB fallback.
- **First-load size**: CanvasKit + fonts + `sqlite3.wasm` is a
  multi-megabyte download; the HTML splash covers the wait, but
  slow connections will feel it. No code-splitting work has been
  done.
