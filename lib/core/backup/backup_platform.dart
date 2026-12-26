/// Storage platform for [BackupService]: backup files in
/// `<app-support>/Madrassa360/backups/` on native, named Drift Wasm
/// stored databases on web. The backup format (scrubbed SQLite copy
/// + `_backup_manifest`) is identical either way.
library;

export 'backup_platform_native.dart'
    if (dart.library.js_interop) 'backup_platform_web.dart';

/// SharedPreferences key of the web backup registry (names/sizes of
/// backups created on web; IndexedDB database names cannot be
/// enumerated). Holds no tenant data beyond the tenant id already in
/// each backup name — the same exposure as the native backups folder
/// the sign-out wipe preserves — so SecureWipe allowlists it.
const String webBackupRegistryKey = 'web_backup_registry_v1';
