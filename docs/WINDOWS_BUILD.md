# Windows Build & Release Guide — Madrasa-360

How to build the Windows desktop app, package the installer, sign it, and
ship a version that the in-app auto-updater (`lib/core/update/`) recognises.

Related: `docs/DEPLOYMENT.md` §5–6 (CI/CD + release process),
`supabase/migrations/018_platform_config.sql` (update backend).

---

## 1. Prerequisites

| Tool | Required version / notes |
|---|---|
| Flutter SDK | **3.47.5 (stable)** — pinned via the `FLUTTER_VERSION` env in all four `.github/workflows/*.yaml` that build/test (ci, coverage, build-android, build-windows). Bump it in all four files together when upgrading. `pubspec.yaml` requires Dart `^3.5.0`. |
| Visual Studio | **Build Tools 2022** (or full VS 2022) with the **"Desktop development with C++"** workload — needed for the C++ Windows runner. |
| Inno Setup | **6.x** — compiles `installer/madrassa360.iss` into the setup EXE. CLI: `iscc`. |
| Windows SDK `signtool` | Ships with the Windows SDK / VS Build Tools — used for code-signing (see §5). |

Verify once:

```powershell
flutter --version      # expect 3.47.5, channel stable
iscc /?                # Inno Setup compiler responds
where signtool         # path to signtool.exe
```

> `installer/madrassa360.iss` is produced by the Windows packaging
> workstream. The `build-windows.yaml` workflow fails fast if it is missing.

---

## 2. Build the app

From the repo root:

```powershell
flutter pub get
flutter build windows --release
```

Output: `build\windows\x64\runner\Release\` — contains `madrasa_360.exe`
plus its DLLs and the `data\` asset bundle. The EXE is **not** redistributable
on its own; always ship the installer (§3).

Debug iteration (no installer needed):

```powershell
flutter run -d windows
```

---

## 3. Build the installer (Inno Setup)

```powershell
iscc installer\madrassa360.iss /O+ /O"installer\Output" /F"Madrassa360-Setup-<version>"
```

CI (`.github/workflows/build-windows.yaml` on pinned `windows-2025`, via
`Minionguyjpro/Inno-Setup-Action`) additionally passes
`/DVersion=<version> /DBuild=<build>` read from root `version.json`, so the
installer's internal `AppVersion` can never drift from the release version;
the `#define` fallbacks in the `.iss` are only for local `iscc` runs. The
workflow's `version` input overrides the version (build still comes from
`version.json`).

Result: `installer\Output\Madrassa360-Setup-<version>.exe`.

---

## 4. Version bump procedure

Four places must agree on every release. Bump them **in one commit**:

1. **`version.json`** (repo root) — `version` and `build`, e.g.
   `{"version": "1.0.1", "build": 2}`. The release workflow verifies the git
   tag equals `v` + this version and fails otherwise.
2. **`pubspec.yaml`** — `version: 1.0.1+2` (must match `version.json`).
3. **`windows/runner/Runner.rc`** — the `#define VERSION_AS_STRING "1.0.0"`
   fallback and `#define VERSION_AS_NUMBER 1,0,0,1` fallback (used when the
   `FLUTTER_VERSION_*` defines are absent). Keep them in sync so the EXE's
   file-properties version is correct.
4. **`platform_config` row in Supabase** (after the release is published):

   ```sql
   update public.platform_config
   set latest_version            = '1.0.1+2',  -- include +build (compared)
       minimum_supported_version = '1.0.0',    -- raise to FORCE the update
       download_url_windows      = 'https://github.com/TalhaGoharWeb/Madrassa-360/releases/download/v1.0.1/Madrassa360-Setup-1.0.1.exe',
       download_url_android      = 'https://github.com/TalhaGoharWeb/Madrassa-360/releases/download/v1.0.1/app-arm64-v8a-release.apk',
       download_url              = 'https://github.com/TalhaGoharWeb/Madrassa-360/releases',  -- neutral fallback only (089)
       release_notes             = 'Short English notes…',
       release_notes_urdu        = 'اردو میں ریلیز نوٹس…',
       updated_at                = now()
   where key = 'default';
   ```

   Semantics (enforced client-side by `UpdateService`):
   * `latest_version` — the newest published build. Clients older than this
     get the *optional* update dialog (dismissible, once per version).
   * `minimum_supported_version` — clients older than this get the
     **blocking** forced-update screen with no dismiss. Raising this is the
     "everyone must update" lever — use it deliberately.
   * The seed migration sets both to `1.0.0` and the legacy `download_url` to the
     Releases page as a placeholder; **the release workflow owns this row
     afterwards** (the seed is `ON CONFLICT DO NOTHING` and never overwrites).

> NOTE (Wave G NEW-H1, migration 089): download URLs are per-platform
> (`download_url_android` / `download_url_windows`); the legacy
> `download_url` is a platform-neutral fallback only and a
> wrong-platform installer in it is never offered to a client.
> `docs/DEPLOYMENT.md` §6 step 5 shows the same SQL.

---

## 5. Code-signing the installer

Unsigned installers trigger Windows SmartScreen warnings. The pipeline:

1. **Real certificate (production):** an EV or OV code-signing certificate.
   Its PFX is stored in **GitHub Secrets** (e.g. `WINDOWS_CERT_PFX_B64` +
   `WINDOWS_CERT_PASSWORD`) and imported at release time by the signing job —
   **never committed to the repo**, never in build logs.
2. **Self-signed / test certificate (local dev only):** creates a cert your
   own machine trusts, so you can exercise the signing step end-to-end
   without buying anything:

   ```powershell
   # 1. Create a self-signed code-signing cert in the Current User store
   $cert = New-SelfSignedCertificate `
     -Type CodeSigningCert `
     -Subject "CN=Madrassa-360 Test" `
     -CertStoreLocation "Cert:\CurrentUser\My" `
     -NotAfter (Get-Date).AddYears(2)

   # 2. Export it (protect the PFX with a password)
   $pw = ConvertTo-SecureString "test-only-password" -AsPlainText -Force
   Export-PfxCertificate -Cert $cert `
     -FilePath "$env:USERPROFILE\madrassa360-test.pfx" -Password $pw

   # 3. Trust it locally (dev machines only — never on user machines)
   Import-Certificate -FilePath "$env:USERPROFILE\madrassa360-test.cer" `
     -CertStoreLocation "Cert:\CurrentUser\Root"

   # 4. Sign the installer (SHA-256, RFC 3161 timestamp)
   signtool sign /fd SHA256 /a `
     /f "$env:USERPROFILE\madrassa360-test.pfx" /p "test-only-password" `
     /tr http://timestamp.digicert.com /td SHA256 `
     "installer\Output\Madrassa360-Setup-1.0.0.exe"

   # 5. Verify
   signtool verify /pa /v "installer\Output\Madrassa360-Setup-1.0.0.exe"
   ```

   A self-signed signature proves the *process* works; it does **not** earn
   SmartScreen reputation — only the production cert in Secrets does that.

Current status (Wave C/D): `build-windows.yaml` signs the installer
automatically **when** the `WINDOWS_CERT_BASE64` +
`WINDOWS_CERT_PASSWORD` GitHub secrets exist, and stays honestly
unsigned (SmartScreen warning) when they do not. Buying the
certificate is an **owner decision** — until then every release is
unsigned. It never fake-signs.

---

## 6. Auto-update behaviour (what the app does)

* On every start, `UpdateGate` (see `lib/core/update/update_service.dart`)
  fetches the `platform_config` row **anonymously** (the row is public-read;
  the check works pre-login).
* **Offline / error → `unknown` → app starts normally.** No dialogs, no
  blocking, no retry loop. Offline users are never bricked by this check.
* `local < latest` → dismissible "update available" dialog, once per version
  (dismissal in SharedPreferences).
* `local < minimum_supported_version` → full-screen blocking gate with
  release notes (Urdu + English) and a "Download update" button
  (`url_launcher`, external browser). No dismiss, back-button disabled.
* There is no per-install device registry in the current code (an earlier
  draft of this guide described one; it was never built).

---

## 7. Troubleshooting

| Symptom | Likely cause / fix |
|---|---|
| `flutter build windows` → "Visual Studio not found" | Install VS Build Tools 2022 with C++ workload; run `flutter doctor`. |
| `iscc` not recognised | Reinstall Inno Setup 6 and tick "Add to PATH", or use its full path. |
| Installer runs but app shows "update required" immediately | `platform_config.minimum_supported_version` is newer than the installed build — check the row, then rebuild with the bumped version (§4). |
| Update check never fires | `UpdateGate` must wrap the app above `MaterialApp` in `main.dart` (one-line wiring — see the doc comment in `update_service.dart`). |
| `signtool` timestamp fails | Timestamp server unreachable — retry; the signature is still valid, only the counter-signature is missing. |

---

## 8. Desktop behaviour (runner + installer contract)

* **Single instance:** a second launch foregrounds the running window.
  If the second launch carries a deep link
  (`io.supabase.madrasa360://login-callback?code=…`, e.g. a password-reset
  email), the link is forwarded to the running instance via the app_links
  `WM_COPYDATA` channel (`SendAppLinkToInstance` in `main.cpp`) — it is
  never silently dropped. A named mutex covers the simultaneous-start race.
* **Protocol registration:** the installer registers the
  `io.supabase.madrasa360` URL protocol under
  `HKLM\Software\Classes` (removed on uninstall). Without it, reset links
  cannot open the app on Windows. The portable zip does **not** register
  the protocol — use the installer if password reset on the PC matters.
* **Window:** default 1280×720 logical, centered in the work area;
  minimum 640×560 logical; size/position/maximized state persist per user
  in `HKCU\Software\Madrassa 360\WindowState` and are restored on the
  next launch (discarded if the saved rect is on a disconnected monitor).
  The title bar follows the in-app theme (light/dark setting), not only
  the Windows theme. Closing the window (X / Alt+F4) asks for confirmation
  first, same as Android back.
* **Data location:** `%APPDATA%\Madrassa 360\Madrassa 360\Madrassa360\`
  (database, `logs\`, crash reports). The double nesting is
  path_provider's CompanyName\ProductName convention (from the exe version
  info) plus the app's own subfolder. Uninstall preserves it; upgrades
  keep it. Nothing user-specific is written under Program Files.
* **Installer:** per-machine (admin) install to
  `C:\Program Files\Madrassa360`, fixed `AppId` so upgrades replace in
  place, `AppMutex` so setup asks to close the running app instead of
  failing on locked files, Windows 10+ required (`MinVersion=10.0`).
  Users without admin rights can use the `windows-portable` CI artifact
  (unzipped Release folder) instead.

## Wave C notes (deep audit 2026-12-13)

- **Unsigned installer / SmartScreen:** until the owner provides
  `WINDOWS_CERT_BASE64` + `WINDOWS_CERT_PASSWORD` GitHub secrets (a paid
  code-signing certificate), the installer is unsigned and Windows
  SmartScreen will warn on first run ("More info" → "Run anyway"). The
  build workflow signs automatically when those secrets exist; it never
  fake-signs.
- **Downgrade guard:** the app refuses to open a local database created
  by a newer schema version (honest Urdu error, file untouched) and
  takes a verified pre-migration backup before upgrading the schema.
  Installing an older build over newer data is therefore safe-fail, not
  silent corruption.
- **CI:** every push compile-checks Windows (debug, dummy .env) and
  verifies all version copies agree with `version.json`
  (`tool/check_versions.py`). Web has no CI job because it cannot
  compile today (WIN-C1) — that is an owner decision, not a green lie.

## Wave D notes (deep audit 2026-12-13, Area 6 remainder)

- **Password reset (WIN-H1):** the reset email now redirects to
  `io.supabase.madrasa360://login-callback` on desktop/iOS (installer
  registers the protocol; runner forwards to the running instance)
  and keeps `https://madrassa360.com/auth/callback` on Android/web.
  **Owner action:** both URLs must be in the Supabase Auth redirect
  allowlist (Dashboard → Authentication → URL Configuration), or
  Supabase falls back to the Site URL and the link opens a browser.
  macOS/Linux do not register the scheme yet (no installer/protocol
  registration there) — reset on those platforms needs that
  registration first. The portable zip also does not register it.
- **Sign-out wipe honesty (WIN-H3):** backups (`Madrassa360/backups`)
  and logs (`Madrassa360/logs`) are never deleted by a wipe. Locked
  files are retried; anything still undeletable is quarantined into
  `backups/` and reported as an INCOMPLETE wipe (log error, last-user
  marker kept so the next different-user login retries) — never
  claimed wiped.
- **Portable vs installed share data (WIN-L):** the portable zip and
  the installed app use the SAME `%APPDATA%` database. Running an
  older portable build against newer data hits the downgrade guard
  (honest refusal, file untouched). They are not isolated profiles.
- **Splash watchdog (WIN-M):** if the first Flutter frame has not
  arrived in 30 s, the native splash is destroyed and the main
  window shown, instead of a topmost splash forever.
- **Installer (WIN-L):** no `[Dirs]` entries (they created folders in
  the installing admin's profile); upgrade deletes stale `{app}\data`
  before installing; uninstall removes the HKLM protocol key and the
  uninstalling user's `HKCU\Software\Madrassa 360` window-state key
  (a different app user's key remains — four harmless DWORDs).
- **CI pinning (WIN-M):** runners pinned (`ubuntu-24.04`,
  `windows-2025`); actions remain on mutable major tags with weekly
  Dependabot review (`.github/dependabot.yml`) — full-SHA pinning
  needs verified SHAs, not invented ones.
- **Version copies (WIN-M):** `tool/check_versions.py` now checks
  every copy: pubspec, Runner.rc string+number, installer
  Version+Build, `lib/main.dart` kAppVersion, app_version fallback.
- **Web:** not a target; blockers documented in `docs/WEB_STATUS.md`.
