/// Native stub for the web stored-database primitives.
///
/// The API surface is identical to `web_database_store_web.dart`; on
/// native platforms databases are files (see
/// `lib/data/local/database_provider_native.dart`) and these calls are
/// programmer errors, so they throw instead of faking success.
library;

import 'dart:typed_data';

import 'package:drift/drift.dart' show DatabaseConnection;

/// One database found in browser storage (OPFS or IndexedDB).
class StoredDatabaseInfo {
  const StoredDatabaseInfo({required this.name, required this.storage});

  /// Database name (the drift `databaseName`, e.g. `madrassa360`).
  final String name;

  /// `opfs` or `indexedDb`.
  final String storage;

  @override
  String toString() => 'StoredDatabaseInfo($storage, $name)';
}

/// Vendored asset locations, relative to the app base URL. Declared
/// here too so the API surface matches the web implementation.
final Uri sqlite3WasmUri = Uri.parse('sqlite3.wasm');
final Uri driftWorkerUri = Uri.parse('drift_worker.js');

Never _unsupported() =>
    throw UnsupportedError('web stored-database API used on a native build');

/// Databases visible in browser storage. OPFS databases are all
/// listed; IndexedDB databases cannot be enumerated by drift, so only
/// [probeName] (when given) is checked there.
Future<List<StoredDatabaseInfo>> listStoredDatabases({String? probeName}) =>
    _unsupported();

/// True when a database called [name] exists in OPFS or IndexedDB.
Future<bool> storedDatabaseExists(String name) => _unsupported();

/// Raw SQLite bytes of the stored database [name], or null when it
/// does not exist. The database must not be open.
Future<Uint8List?> exportStoredDatabase(String name) => _unsupported();

/// Delete the stored database [name] from every browser storage and
/// verify it is gone. Throws [StateError] when it still exists
/// afterwards — a wipe must never be claimed that did not happen.
/// The database must not be open.
Future<void> deleteStoredDatabase(String name) => _unsupported();

/// Open the stored database [name], seeding it from
/// [initializeBytes] when it does not exist yet.
Future<DatabaseConnection> openStoredDatabase(
  String name, {
  Uint8List? initializeBytes,
  bool enableMigrations = true,
}) =>
    _unsupported();
