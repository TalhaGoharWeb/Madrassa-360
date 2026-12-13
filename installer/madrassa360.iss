; ─────────────────────────────────────────────────────────────────────────
; Madrassa 360 — Windows installer (Inno Setup 6)
;
; Build from the repo root:
;     iscc installer\madrassa360.iss
; (install Inno Setup 6 first — see installer/README.md)
;
; VERSION SOURCE OF TRUTH: version.json at the repo root.
; Release workflow: bump version.json {"version","build"} AND pubspec.yaml,
; then mirror the version in the {#Version} define below. The AppId GUID is
; FIXED forever — it is what makes upgrades replace the old install instead
; of creating a parallel one.
;
; CI (build-windows.yaml) passes /DVersion + /DBuild read from version.json,
; so the installed version can never drift from the release version; the
; defines below are only the fallback for a local `iscc` run.
; ─────────────────────────────────────────────────────────────────────────

#ifndef Version
#define Version "1.0.0"
#endif
#ifndef Build
#define Build "1"
#endif

[Setup]
; FIXED AppId — never change this GUID. Recorded here as the single source.
AppId={{0D1951C1-1D4E-4229-9EB3-8AEB0486928E}
AppName=Madrassa 360
AppVersion={#Version}.{#Build}
AppVerName=Madrassa 360 {#Version}
AppPublisher=Madrassa 360
DefaultDirName={autopf}\Madrassa360
DefaultGroupName=Madrassa 360
DisableProgramGroupPage=no
OutputDir=..\dist
OutputBaseFilename=Madrassa360-Setup-{#Version}
Compression=lzma2/ultra64
SolidCompression=yes
WizardStyle=modern
; Branded installer + Add/Remove Programs icon (same .ico the exe uses).
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\madrasa_360.exe
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
; Flutter's Windows embedder requires Windows 10+; fail with a clean
; message on older systems instead of installing an app that crashes.
MinVersion=10.0
; The runner holds this mutex while running (main.cpp). Setup and the
; uninstaller check it and ask the user to close the app first, instead
; of failing on locked files mid-upgrade.
AppMutex=Madrassa360.SingleInstance
CloseApplications=yes
; Versioned upgrades: same AppId + higher AppVersion replaces in place.
UsePreviousAppDir=yes
DirExistsWarning=no
; Keep the uninstaller from offering to reboot; nothing we install needs it.
RestartIfNeededByRun=no
; Per-machine install under Program Files — requires elevation.
PrivilegesRequired=admin
UninstallDisplayName=Madrassa 360
; Displayed version in "Add/Remove Programs".
VersionInfoVersion={#Version}.{#Build}
VersionInfoDescription=Madrassa 360 — Madrasa Management Platform installer

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "Create a &desktop shortcut"; GroupDescription: "Additional shortcuts:"; Flags: checkedonce
Name: "startmenuentry"; Description: "Create a &Start Menu entry"; GroupDescription: "Additional shortcuts:"; Flags: checkedonce

; [Dirs] intentionally ABSENT (WIN-L): this is a per-machine admin
; install, so {userappdata} here resolves to the INSTALLING ADMIN's
; profile, not the madrasa user's — the old entries created empty
; folders in the wrong profile and protected nothing. The app itself
; creates its data directory on first run under the real user's
; %APPDATA%\Madrassa 360\Madrassa 360\Madrassa360 (path_provider
; CompanyName\ProductName + app subfolder; database, logs, crashes).
; The uninstaller never touches it (see [UninstallDelete] below), so
; data survives upgrades and uninstalls. Do not "tidy" the nested
; path without a data migration.

[InstallDelete]
; WIN-L stale files on upgrade: the Flutter asset bundle ({app}\data)
; is replaced wholesale — delete it first so assets removed/renamed
; in a newer build do not linger and get loaded. Program files
; (exe/DLLs) are overwritten via ignoreversion in [Files]. User data
; is NOT under {app} and is never touched here.
Type: filesandordirs; Name: "{app}\data"

[Files]
; Release build output of `flutter build windows --release`.
; The exe is madrasa_360.exe (package name); branding is "Madrassa 360".
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\Madrassa 360"; Filename: "{app}\madrasa_360.exe"; Tasks: startmenuentry
Name: "{autodesktop}\Madrassa 360"; Filename: "{app}\madrasa_360.exe"; Tasks: desktopicon

[Registry]
; Custom URL protocol for Supabase auth callbacks (password reset /
; magic links): io.supabase.madrasa360://login-callback?code=…
; Without this registration the reset email link cannot open the app on
; Windows at all. The running instance receives the link via the
; app_links WM_COPYDATA forwarding in main.cpp. HKLM because the install
; is per-machine; uninsdeletekey removes the whole scheme on uninstall.
Root: HKLM; Subkey: "Software\Classes\io.supabase.madrasa360"; ValueType: string; ValueName: ""; ValueData: "URL:Madrassa 360 Auth Callback"; Flags: uninsdeletekey
Root: HKLM; Subkey: "Software\Classes\io.supabase.madrasa360"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKLM; Subkey: "Software\Classes\io.supabase.madrasa360\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: "{app}\madrasa_360.exe,0"
Root: HKLM; Subkey: "Software\Classes\io.supabase.madrasa360\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\madrasa_360.exe"" ""%1"""
; WIN-L registry leftovers: the runner saves window placement under
; HKCU\Software\Madrassa 360\WindowState. Remove that key on
; uninstall. Caveat: a per-machine uninstall runs elevated, so HKCU
; is the uninstalling admin's hive — when the app user differs, their
; WindowState key remains (harmless: four DWORDs, reused on reinstall;
; documented in installer/README.md).
Root: HKCU; Subkey: "Software\Madrassa 360"; Flags: uninsdeletekey

[Run]
Filename: "{app}\madrasa_360.exe"; Description: "Launch Madrassa 360"; Flags: nowait postinstall skipifsilent

[UninstallDelete]
; Intentionally EMPTY: user data under
; %APPDATA%\Madrassa 360\Madrassa 360\Madrassa360 is preserved.
; Type=filesandordirs would nuke the database — never add {userappdata} here.
; To fully remove all traces, delete that folder manually
; (documented in installer/README.md).
