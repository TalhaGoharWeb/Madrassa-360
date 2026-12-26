/// Riverpod providers for the local Drift database.
///
/// Native: SQLite file in the per-OS application-support directory
/// (`database_provider_native.dart`). Web: Drift Wasm stored database
/// in OPFS/IndexedDB (`database_provider_web.dart`). Both offer the
/// identical platform-neutral API — paths are [String]s (a file path
/// on native, a stored-database name on web), never `File`/`Directory`,
/// so importers compile on every platform:
///
///   * [openDatabase] / [closeDatabase] / [appDatabaseProvider]
///   * [wipeAndReopenDatabase] (SEC-H12 sign-out wipe, WIN-H3 honest)
///   * [quarantineAndReopenDatabase] (SYNC-C1 account switch)
///   * [databaseFile], [guardDatabaseOpen] (Wave C schema guard),
///     [deleteFilesWithRetry], [testSupportDirOverride]
///   * [DatabaseDowngradeException], [sqliteUserVersion],
///     [decideDatabaseOpen], [DatabaseOpenAction]
library;

export 'database_provider_common.dart';
export 'database_provider_native.dart'
    if (dart.library.js_interop) 'database_provider_web.dart';
