/// Web implementation of the stored-database primitives, backed by
/// Drift's Wasm storage probe (`package:drift/wasm.dart`).
///
/// Storage reality (drift 2.36): databases live in OPFS (preferred)
/// or IndexedDB. OPFS databases can be enumerated; IndexedDB ones
/// cannot — drift can only probe one known name at a time. Callers
/// that need a list (backups, quarantines) therefore keep a
/// SharedPreferences registry of names they created and union it with
/// what the probe can see.
///
/// Asset names are relative URIs resolved against the page URL (the
/// Flutter web base href); `web/sqlite3.wasm` and
/// `web/drift_worker.js` are vendored — see `tool/web_assets.md`.
library;

import 'dart:typed_data';

import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/wasm.dart';

import '../observability/app_logger.dart';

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

/// Vendored asset locations, relative to the app base URL.
final Uri sqlite3WasmUri = Uri.parse('sqlite3.wasm');
final Uri driftWorkerUri = Uri.parse('drift_worker.js');

Future<WasmProbeResult> _probe(String? name) => WasmDatabase.probe(
      sqlite3Uri: sqlite3WasmUri,
      driftWorkerUri: driftWorkerUri,
      databaseName: name,
    );

StoredDatabaseInfo _info(ExistingDatabase e) =>
    StoredDatabaseInfo(name: e.$2, storage: e.$1.name);

/// Databases visible in browser storage. OPFS databases are all
/// listed; IndexedDB databases cannot be enumerated by drift, so only
/// [probeName] (when given) is checked there.
Future<List<StoredDatabaseInfo>> listStoredDatabases({
  String? probeName,
}) async {
  final probed = await _probe(probeName);
  return probed.existingDatabases.map(_info).toList();
}

/// True when a database called [name] exists in OPFS or IndexedDB.
Future<bool> storedDatabaseExists(String name) async {
  final probed = await _probe(name);
  return probed.existingDatabases.any((e) => e.$2 == name);
}

/// Raw SQLite bytes of the stored database [name], or null when it
/// does not exist. The database must not be open.
Future<Uint8List?> exportStoredDatabase(String name) async {
  final probed = await _probe(name);
  for (final existing in probed.existingDatabases) {
    if (existing.$2 != name) continue;
    try {
      final bytes = await probed.exportDatabase(existing);
      if (bytes != null) return bytes;
    } catch (e) {
      AppLogger().warning(
        'exportStoredDatabase($name) from ${existing.$1.name} failed',
        error: e,
      );
    }
  }
  return null;
}

/// Delete the stored database [name] from every browser storage and
/// verify it is gone. Throws [StateError] when it still exists
/// afterwards — a wipe must never be claimed that did not happen.
/// The database must not be open.
Future<void> deleteStoredDatabase(String name) async {
  final probed = await _probe(name);
  for (final existing in probed.existingDatabases) {
    if (existing.$2 != name) continue;
    await probed.deleteDatabase(existing);
  }
  // Verify with a fresh probe: deleteDatabase returning normally is
  // not proof the bytes are gone (WIN-H3 honesty, web edition).
  if (await storedDatabaseExists(name)) {
    throw StateError(
      'stored database "$name" still exists after deleteDatabase',
    );
  }
}

/// Open the stored database [name], seeding it from
/// [initializeBytes] when it does not exist yet.
///
/// When the database already exists, the storage implementation
/// matching its current home (OPFS vs IndexedDB) is chosen so the
/// existing bytes are the ones opened — never a fresh empty database
/// in the other storage.
Future<DatabaseConnection> openStoredDatabase(
  String name, {
  Uint8List? initializeBytes,
  bool enableMigrations = true,
}) async {
  final probed = await _probe(name);
  final available = probed.availableStorages.toList()
    ..sort((a, b) => a.index.compareTo(b.index));
  var chosen =
      available.isEmpty ? WasmStorageImplementation.inMemory : available.first;
  for (final existing in probed.existingDatabases) {
    if (existing.$2 != name) continue;
    final matching =
        available.where((impl) => impl.storageApi == existing.$1).toList();
    if (matching.isNotEmpty) chosen = matching.first;
    break;
  }
  if (chosen == WasmStorageImplementation.inMemory) {
    AppLogger().error(
      'openStoredDatabase($name): browser offers no persistent '
      'storage (missing: ${probed.missingFeatures}); data will NOT '
      'survive a reload',
    );
  }
  return probed.open(
    chosen,
    name,
    initializeDatabase: initializeBytes == null ? null : () => initializeBytes,
    enableMigrations: enableMigrations,
  );
}
