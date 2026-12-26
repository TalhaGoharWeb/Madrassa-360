/// بیک اپ سروس — One-file offline tenant backup & restore.
///
/// USER REQUIREMENT (hard): every madrasa must be able to save its data
/// in ONE single file, and it must work OFFLINE (Pakistan has severe
/// internet problems).
///
/// SYNC-H7 honesty (Wave D): this backup is the LOCAL offline
/// database for ONE tenant — it is NOT the madrasa's complete data.
/// Direct-module records that live only on the server (canteen,
/// meetings, certificates, installment plans, donations, salary,
/// timetable, transport, masjid, homework, daily records, hostel)
/// are NOT in this file, and the manifest + UI say so
/// (`completeness: local_offline_data_only`). The file contains
/// plaintext personal data (including CNICs from 071 admission
/// fields): there is no cipher dependency in the app today
/// (`crypto` is hash-only), so treat the file like a register —
/// the cloud copy is opt-in per backup, never automatic.
///
///   backup  = VACUUM INTO (consistent snapshot, safe while the app
///             writes) → scrub other tenants' rows → VACUUM (purge
///             freed pages) → `_backup_manifest` written INTO the
///             copy → one `.db` file for a USB stick.
///
/// The manifest (tenant_id, exported_at, app_version, schema_version,
/// per-table row counts, SHA-256 of the data) travels INSIDE the file, so
/// [verifyBackup] can validate a backup with zero connectivity and
/// [restoreBackup] can refuse a corrupt / foreign / wrong-schema file
/// before touching the live database.
///
/// OFFLINE-FIRST: create / verify / restore / list / delete need no
/// network at all. The optional cloud copy reuses the existing
/// `pending_uploads` machinery (see PendingUploadQueue) and is strictly
/// best-effort — the local file is the source of truth.
///
/// SAFETY RULES (enforced here, not just in the UI):
///   1. `restoreBackup` throws unless `verifyBackup` passes.
///   2. `restoreBackup` throws unless the caller passes the exact typed
///      confirmation phrase ([restoreConfirmationPhrase]).
///   3. `restoreBackup` throws on tenant_id mismatch (no cross-tenant restore).
///   4. The live DB is never overwritten without a timestamped pre-restore
///      copy, and a failed integrity check rolls that copy back.
///   5. `deleteBackup` refuses anything outside the backups directory and
///      refuses the live DB path.
///
/// SYNC-C3 (2026-12-13 audit): verifyBackup used to look for the
/// manifest in the data-table list that deliberately excludes it, so
/// every backup failed verification and restore always threw. Fixed;
/// covered by the round-trip test in
/// test/unit/backup_round_trip_test.dart.

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';

import '../../data/local/app_database.dart';
import '../../data/local/database_provider.dart';
import '../errors/error_boundary.dart';
import '../notifications/notification_triggers.dart';
import '../observability/app_logger.dart';
import '../update/app_version.dart';
import 'backup_platform.dart';

/// Derived from the single compiled-in fallback (Wave G NEW-H2: was a
/// hand-synced literal outside check_versions.py coverage). There is
/// deliberately no package_info_plus dependency — the manifest just
/// needs a human-readable app version string.
const String kBackupAppVersion = kFallbackAppVersion;

/// The manifest as read back from a backup file's `_backup_manifest` table.
class BackupManifest {
  BackupManifest({
    required this.tenantId,
    required this.exportedAt,
    required this.appVersion,
    required this.schemaVersion,
    required this.rowCounts,
    required this.dataSha256,
    this.scope = 'whole_device_legacy',
    this.completeness = 'unknown_legacy',
  });

  final String tenantId;
  final DateTime exportedAt;
  final String appVersion;
  final int schemaVersion;
  final Map<String, int> rowCounts;
  final String dataSha256;

  /// SYNC-H7: 'tenant' = other tenants scrubbed before manifest;
  /// 'whole_device_legacy' = pre-Wave-D backup (may contain every
  /// tenant that ever signed in on the device).
  final String scope;

  /// SYNC-H7: 'local_offline_data_only' = server-only direct-module
  /// records are absent; never claim COMPLETE. Legacy backups read
  /// 'unknown_legacy'.
  final String completeness;

  int get totalRows => rowCounts.values.fold(0, (a, b) => a + b);

  static BackupManifest fromRows(Map<String, String> kv) {
    final rowCounts = <String, int>{};
    final decoded = jsonDecode(kv['row_counts'] ?? '{}');
    if (decoded is Map) {
      decoded.forEach((k, v) {
        rowCounts['$k'] = (v as num).toInt();
      });
    }
    return BackupManifest(
      tenantId: kv['tenant_id'] ?? '',
      exportedAt: DateTime.tryParse(kv['exported_at'] ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      appVersion: kv['app_version'] ?? 'unknown',
      schemaVersion: int.tryParse(kv['schema_version'] ?? '') ?? -1,
      rowCounts: rowCounts,
      dataSha256: kv['data_sha256'] ?? '',
      scope: kv['scope'] ?? 'whole_device_legacy',
      completeness: kv['completeness'] ?? 'unknown_legacy',
    );
  }
}

/// Canonical JSON encoding of one table row for the backup data
/// checksum: columns JSON-encoded with sorted keys, so key insertion order
/// (which SQLite does not guarantee across connections) cannot change the
/// hash. Extracted from [BackupService._dataChecksum] for unit testing —
/// the encoding is unchanged.
@visibleForTesting
String canonicalRowJson(Map<String, dynamic> row) {
  final sorted = Map.fromEntries(
    row.entries.toList()..sort((a, b) => a.key.compareTo(b.key)),
  );
  return jsonEncode(sorted);
}

/// Structured outcome of [BackupService.verifyBackup].
class BackupVerification {
  BackupVerification({
    required this.path,
    required this.valid,
    required this.reasons,
    this.manifest,
  });

  final String path;
  final bool valid;
  final List<String> reasons;
  final BackupManifest? manifest;
}

/// What [BackupService.createBackup] produced.
class BackupResult {
  BackupResult({
    required this.path,
    required this.manifest,
    required this.sizeBytes,
    this.cloudUploadId,
  });

  /// Backup location: a `.db` file path on native, a stored-database
  /// name on web.
  final String path;
  final BackupManifest manifest;
  final int sizeBytes;
  final String? cloudUploadId;
}

/// One row of [BackupService.listBackups].
class BackupMetadata {
  BackupMetadata({
    required this.path,
    required this.sizeBytes,
    required this.modifiedAt,
    this.manifest,
    this.cloudStatus,
    this.note,
  });

  /// Backup location: a `.db` file path on native, a stored-database
  /// name on web.
  final String path;
  final int sizeBytes;
  final DateTime modifiedAt;
  final BackupManifest? manifest; // null => not a Madrassa-360 backup
  final String? cloudStatus; // pending_uploads.status or null
  final String? note;
}

/// What [BackupService.restoreBackup] did (for the UI/audit log).
class RestoreReport {
  RestoreReport({
    required this.restoredFrom,
    required this.preRestoreCopy,
    required this.manifest,
  });

  final String restoredFrom;
  final String preRestoreCopy;
  final BackupManifest manifest;
}

class BackupService {
  BackupService({
    required AppDatabase db,
    required String tenantId,
    this.appVersion = kBackupAppVersion,
  })  : _db = db,
        _tenantId = tenantId;

  final AppDatabase _db;
  final String _tenantId;
  final String appVersion;

  // ── constants ──────────────────────────────────────────────────

  /// Name of the manifest table written into every backup copy.
  static const manifestTable = '_backup_manifest';

  /// The user must TYPE this exact phrase to authorize a restore.
  /// The UI collects it; this service enforces it. Case-sensitive.
  static const restoreConfirmationPhrase = 'RESTORE';

  static const backupFilePrefix = 'madrassa360-backup';
  static const preRestorePrefix = 'madrassa360-pre-restore';

  /// Supabase Storage bucket for best-effort cloud copies. The bucket must
  /// exist (created by platform ops); objects land at
  /// `{tenant_id}/backups/<fileName>`. See docs/BACKUP_RESTORE.md.
  static const cloudBucket = 'tenant-backups';

  /// SYNC-H7 manifest values (see [BackupManifest.scope] /
  /// [BackupManifest.completeness]).
  static const scopeTenant = 'tenant';
  static const completenessLocalOnly = 'local_offline_data_only';

  /// Keys that MUST be present in every manifest.
  static const requiredManifestKeys = <String>{
    'tenant_id',
    'exported_at',
    'app_version',
    'schema_version',
    'row_counts',
    'data_sha256',
  };

  // ── locations ──────────────────────────────────────────────────

  /// Backups location: `<appSupport>/Madrassa360/backups` on native
  /// (created on demand; under %APPDATA% on Windows, never Program
  /// Files), empty on web where backups are stored databases.
  Future<String> defaultBackupDir() => BackupPlatform.defaultBackupDirPath();

  String _timestamp() {
    final t = DateTime.now().toUtc();
    String two(int n) => n.toString().padLeft(2, '0');
    // Milliseconds included: two backups (or a backup + pre-restore
    // copy) inside the same second must not overwrite each other.
    return '${t.year}${two(t.month)}${two(t.day)}-'
        '${two(t.hour)}${two(t.minute)}${two(t.second)}'
        '${t.millisecond.toString().padLeft(3, '0')}';
  }

  // ── create ─────────────────────────────────────────────────────

  /// Create a one-file backup of the live database.
  ///
  /// Steps: VACUUM INTO consistent snapshot → scrub other tenants →
  /// VACUUM → per-table row counts + SHA-256 → write
  /// `_backup_manifest` INTO the copy → optional cloud-copy enqueue.
  ///
  /// Works fully offline. The cloud copy is opt-in
  /// ([enqueueCloudCopy], default false — SYNC-H7); when requested,
  /// the sync engine drains the standalone upload on its next
  /// online cycle.
  Future<BackupResult> createBackup({
    String? destinationDir,
    // SYNC-H7: cloud copy is OPT-IN. The file holds plaintext CNICs
    // and the tenant-backups bucket only exists once migration 086
    // is applied; silently enqueueing an upload of the whole local
    // DB on every backup was neither honest nor safe. The backup
    // screen's explicit cloud-copy action remains available (and
    // the sync engine now actually drains standalone uploads).
    bool enqueueCloudCopy = false,
  }) async {
    if (enqueueCloudCopy && !BackupPlatform.supportsCloudCopy) {
      // Fail before creating anything rather than report a cloud
      // copy that was never enqueued.
      throw UnsupportedError(
        'cloud copy of backups is not available on this platform; '
        'create the local backup without it',
      );
    }
    final fileName =
        '${BackupService.backupFilePrefix}-$_tenantId-${_timestamp()}.db';
    // Consistent snapshot (native: VACUUM INTO under SQLite locking;
    // web: verified export of the stored database — see
    // backup_platform_web.dart).
    final snapshot = await BackupPlatform.snapshotLiveDatabase(
      liveDb: _db,
      fileName: fileName,
      destinationDir: destinationDir,
    );
    final copyPath = snapshot.path;

    BackupManifest manifest;
    AppDatabase? copyDb;
    try {
      copyDb = snapshot.copyDb;
      // SYNC-H7 multi-tenant leak: the local DB is ONE file for every
      // tenant that signed in on this device, but the manifest named
      // only the active tenant — a "tenant backup" carried other
      // madrasas' students and CNICs. Scrub every other tenant's
      // rows, then VACUUM so freed pages (with the scrubbed bytes)
      // do not linger in the file.
      await _scrubOtherTenants(copyDb);
      await copyDb.customStatement('VACUUM;');
      final rowCounts = await _tableRowCounts(copyDb);
      final sha = await _dataChecksum(copyDb);
      await _writeManifest(copyDb, rowCounts, sha);
      manifest = BackupManifest(
        tenantId: _tenantId,
        exportedAt: DateTime.now().toUtc(),
        appVersion: appVersion,
        schemaVersion: _db.schemaVersion,
        rowCounts: rowCounts,
        dataSha256: sha,
        scope: scopeTenant,
        completeness: completenessLocalOnly,
      );
    } finally {
      await copyDb?.close();
    }

    final sizeBytes = await BackupPlatform.backupSizeBytes(copyPath);
    await BackupPlatform.registerCreatedBackup(
      copyPath,
      sizeBytes: sizeBytes,
    );

    String? uploadId;
    if (enqueueCloudCopy) {
      uploadId = await BackupPlatform.enqueueCloudCopy(
        db: _db,
        tenantId: _tenantId,
        backupPath: copyPath,
        bucket: cloudBucket,
      );
    }

    // Local-first notification — best-effort: a notification failure must
    // never fail the backup.
    try {
      await NotificationTriggers.onBackupCompleted(
        _db,
        tenantId: _tenantId,
        filePath: copyPath,
        sizeBytes: sizeBytes,
        cloudUploadId: uploadId,
      );
    } catch (e, st) {
      ErrorBoundary.handleErrorSimple(e, st, tag: 'backup/post-notify');
    }

    return BackupResult(
      path: copyPath,
      manifest: manifest,
      sizeBytes: sizeBytes,
      cloudUploadId: uploadId,
    );
  }

  /// Delete every row that does not belong to this service's tenant
  /// from the backup copy: for each user table carrying a
  /// `tenant_id` column, rows of other tenants (or NULL) go.
  Future<void> _scrubOtherTenants(AppDatabase copyDb) async {
    for (final table in await _userTables(copyDb)) {
      final cols =
          await copyDb.customSelect('PRAGMA table_info("$table")').get();
      final hasTenant = cols.any((r) => '${r.data['name']}' == 'tenant_id');
      if (!hasTenant) continue;
      await copyDb.customUpdate(
        'DELETE FROM "$table" '
        'WHERE tenant_id IS NULL OR tenant_id <> ?',
        variables: [Variable.withString(_tenantId)],
      );
    }
  }

  /// User tables in the database, discovered dynamically so the manifest
  /// survives future schema migrations. Excludes SQLite internals and the
  /// manifest table itself (written after the checksum is computed).
  Future<List<String>> _userTables(AppDatabase db) async {
    final rows = await db
        .customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table' "
          "AND name NOT LIKE 'sqlite_%' AND name != '$manifestTable' "
          'ORDER BY name',
        )
        .get();
    return rows.map((r) => '${r.data['name']}').toList();
  }

  Future<Map<String, int>> _tableRowCounts(AppDatabase db) async {
    final counts = <String, int>{};
    for (final table in await _userTables(db)) {
      final rows =
          await db.customSelect('SELECT COUNT(*) AS c FROM "$table"').get();
      counts[table] = ((rows.first.data['c'] as num?)?.toInt() ?? 0);
    }
    return counts;
  }

  /// Deterministic SHA-256 over the data: for every user table (name
  /// order), every row in rowid order, every column JSON-encoded with
  /// sorted keys. The manifest table itself is excluded — the checksum
  /// covers exactly what existed BEFORE the manifest was written, which
  /// is what [verifyBackup] recomputes.
  Future<String> _dataChecksum(AppDatabase db) async {
    final bytes = BytesBuilder(copy: false);
    for (final table in await _userTables(db)) {
      bytes.add(utf8.encode('table:$table\n'));
      final rows =
          await db.customSelect('SELECT * FROM "$table" ORDER BY rowid').get();
      for (final row in rows) {
        bytes.add(utf8.encode('${canonicalRowJson(row.data)}\n'));
      }
    }
    return sha256.convert(bytes.toBytes()).toString();
  }

  Future<void> _writeManifest(
    AppDatabase db,
    Map<String, int> rowCounts,
    String sha,
  ) async {
    // DROP first: after a restore the live database itself carries a
    // _backup_manifest table, so the next backup's copy already has
    // one and a bare CREATE TABLE would throw — making every backup
    // after the first restore fail.
    await db.customStatement('DROP TABLE IF EXISTS $manifestTable');
    await db.customStatement(
      'CREATE TABLE $manifestTable (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
    );
    final kv = <String, String>{
      'tenant_id': _tenantId,
      'exported_at': DateTime.now().toUtc().toIso8601String(),
      'app_version': appVersion,
      'schema_version': _db.schemaVersion.toString(),
      'row_counts': jsonEncode(rowCounts),
      'data_sha256': sha,
      'scope': scopeTenant,
      'completeness': completenessLocalOnly,
      // Plaintext warning travels with the file (SYNC-H7): no cipher
      // dependency exists in the app, so the backup is NOT encrypted.
      'encryption': 'none_plaintext_sensitive',
    };
    for (final entry in kv.entries) {
      await db.customInsert(
        'INSERT INTO $manifestTable (key, value) VALUES (?, ?)',
        variables: [
          Variable.withString(entry.key),
          Variable.withString(entry.value),
        ],
      );
    }
  }

  // ── verify ─────────────────────────────────────────────────────

  /// Verify a backup file WITHOUT trusting it. Opens the file with
  /// `PRAGMA query_only = ON` (no write is possible), then checks:
  /// SQLite magic header → manifest present & complete → schema_version
  /// compatibility → per-table row counts → data SHA-256.
  ///
  /// Returns a structured result; never throws for a bad file (only for
  /// programmer errors). Fully offline.
  Future<BackupVerification> verifyBackup(String path) async {
    final reasons = <String>[];
    final probe = await BackupPlatform.probeBackup(path);
    if (!probe.exists) {
      return BackupVerification(
        path: path,
        valid: false,
        reasons: ['file_not_found'],
      );
    }
    final size = probe.sizeBytes;
    if (size < 100) {
      return BackupVerification(
        path: path,
        valid: false,
        reasons: ['file_too_small:$size'],
      );
    }
    // Cheap pre-check: SQLite files start with a fixed 16-byte magic.
    if (utf8.decode(probe.header, allowMalformed: true) !=
        'SQLite format 3\u0000') {
      return BackupVerification(
        path: path,
        valid: false,
        reasons: ['not_a_sqlite_file'],
      );
    }

    AppDatabase? db;
    try {
      db = await BackupPlatform.openBackupDatabase(path);
      // Belt and braces: even if our own code had a write bug, SQLite
      // itself will refuse writes on this connection.
      await db.customStatement('PRAGMA query_only = ON;');

      // SYNC-C3 root cause: _userTables deliberately EXCLUDES the
      // manifest table (it is written after the checksum), so checking
      // `tables.contains(manifestTable)` here failed for every backup
      // ever created and restore always threw. Ask sqlite_master for
      // the manifest directly; `tables` stays the data-table list for
      // the row-count / checksum checks below.
      final tables = await _userTables(db);
      final manifestRows = await db
          .customSelect(
            "SELECT name FROM sqlite_master WHERE type = 'table' "
            "AND name = '$manifestTable'",
          )
          .get();
      if (manifestRows.isEmpty) {
        return BackupVerification(
          path: path,
          valid: false,
          reasons: ['manifest_missing'],
        );
      }

      final kv = <String, String>{};
      final mrows =
          await db.customSelect('SELECT key, value FROM $manifestTable').get();
      for (final r in mrows) {
        kv['${r.data['key']}'] = '${r.data['value']}';
      }
      final missing = requiredManifestKeys.difference(kv.keys.toSet());
      if (missing.isNotEmpty) {
        reasons.add('manifest_incomplete:${missing.join(',')}');
      }
      final manifest = BackupManifest.fromRows(kv);

      if (manifest.tenantId.isEmpty) {
        reasons.add('manifest_tenant_missing');
      }
      if (manifest.dataSha256.isEmpty) {
        reasons.add('manifest_checksum_missing');
      }
      // Schema policy: restore only into the SAME schema version. Older or
      // newer backups are reported, never silently restored — a migration
      // path must be explicit (see docs/BACKUP_RESTORE.md).
      if (manifest.schemaVersion != _db.schemaVersion) {
        reasons.add(
          'schema_mismatch:backup=${manifest.schemaVersion},app=${_db.schemaVersion}',
        );
      }

      // Row counts — recompute only for tables the manifest knows about,
      // so a backup from a newer schema (extra tables) fails on the
      // schema check above, not here.
      if (reasons.isEmpty ||
          !reasons.any((r) => r.startsWith('schema_mismatch'))) {
        for (final entry in manifest.rowCounts.entries) {
          if (!tables.contains(entry.key)) {
            reasons.add('table_missing_in_file:${entry.key}');
            continue;
          }
          final crows = await db
              .customSelect('SELECT COUNT(*) AS c FROM "${entry.key}"')
              .get();
          final actual = ((crows.first.data['c'] as num?)?.toInt() ?? -1);
          if (actual != entry.value) {
            reasons.add(
              'row_count_mismatch:${entry.key}:manifest=${entry.value},actual=$actual',
            );
          }
        }
        final actualSha = await _dataChecksum(db);
        if (actualSha != manifest.dataSha256) {
          reasons.add('checksum_mismatch');
        }
      }

      return BackupVerification(
        path: path,
        valid: reasons.isEmpty,
        reasons: reasons,
        manifest: manifest,
      );
    } catch (e, st) {
      // Phase 7: classify + log through the error boundary. The returned
      // verification still carries only a one-line failure reason.
      ErrorBoundary.handleErrorSimple(e, st, tag: 'backup/verify');
      return BackupVerification(
        path: path,
        valid: false,
        reasons: ['open_failed:${e.toString().split('\n').first}'],
      );
    } finally {
      await db?.close();
    }
  }

  // ── restore ────────────────────────────────────────────────────

  /// Restore the live database from a backup file.
  ///
  /// Exact steps:
  ///   1. [confirmationToken] must equal [restoreConfirmationPhrase]
  ///      (the UI makes the user TYPE it — enforced here).
  ///   2. [verifyBackup] must pass; tenant_id must equal this service's.
  ///   3. WAL-checkpoint the live DB, then copy it to a timestamped
  ///      pre-restore file in the backups dir (never overwritten).
  ///   4. Close the live connection, remove stale -wal/-shm sidecars,
  ///      copy the backup over the live DB path.
  ///   5. Re-open via [openDatabase] and run `PRAGMA integrity_check`.
  ///   6. On ANY failure after step 3, roll back from the pre-restore
  ///      copy and rethrow.
  ///
  /// Returns the freshly opened database AND a [RestoreReport]. The caller
  /// MUST rebuild the `appDatabaseProvider` override with the returned
  /// instance (or restart the app) — the old override still points at the
  /// closed connection. See docs/BACKUP_RESTORE.md.
  Future<({AppDatabase db, RestoreReport report})> restoreBackup(
    String path, {
    required String confirmationToken,
  }) async {
    if (confirmationToken != restoreConfirmationPhrase) {
      throw StateError(
        'Restore requires the typed confirmation phrase. '
        'Pass confirmationToken: BackupService.restoreConfirmationPhrase.',
      );
    }

    final verification = await verifyBackup(path);
    if (!verification.valid) {
      throw StateError(
        'Backup did not verify: ${verification.reasons.join('; ')}',
      );
    }
    final manifest = verification.manifest!;
    if (manifest.tenantId != _tenantId) {
      throw StateError(
        'Cross-tenant restore blocked: backup belongs to tenant '
        '${manifest.tenantId}, this session is $_tenantId.',
      );
    }

    // SYNC-H7: consistent snapshot for the pre-restore copy too —
    // checkpoint + raw copy could tear under live writes, and this
    // copy is the rollback safety net.
    final preRestoreSnapshot = await BackupPlatform.snapshotLiveDatabase(
      liveDb: _db,
      fileName:
          '${BackupService.preRestorePrefix}-$_tenantId-${_timestamp()}.db',
    );
    final preRestorePath = preRestoreSnapshot.path;
    await preRestoreSnapshot.copyDb.close();
    if (await BackupPlatform.backupSizeBytes(preRestorePath) == 0) {
      throw StateError('Pre-restore snapshot failed — aborting restore.');
    }

    try {
      // Close the live connection BEFORE touching its file. (WAL mode:
      // the checkpointer runs inside close.)
      await closeDatabase();

      // Replace the live database with the backup (native: file copy
      // + stale-sidecar removal; web: delete + seed from bytes).
      await BackupPlatform.replaceLiveDatabase(path);

      // Re-open through the provider machinery so _instance is memoized
      // again for the rest of the app.
      final fresh = await openDatabase();
      final check = await fresh.customSelect('PRAGMA integrity_check').get();
      final ok = check.isNotEmpty &&
          '${check.first.data.values.first}'.toLowerCase() == 'ok';
      if (!ok) {
        throw StateError('integrity_check failed on the restored database.');
      }

      return (
        db: fresh,
        report: RestoreReport(
          restoredFrom: path,
          preRestoreCopy: preRestorePath,
          manifest: manifest,
        ),
      );
    } catch (e, st) {
      // Phase 7: classify + log before attempting the rollback.
      ErrorBoundary.handleErrorSimple(e, st, tag: 'backup/restore');
      // Roll back: put the pre-restore copy back and reopen, so the app
      // is never left with a half-restored database.
      try {
        await closeDatabase();
        await BackupPlatform.replaceLiveDatabase(preRestorePath);
        await openDatabase();
      } catch (rollbackErr) {
        AppLogger().warning(
          'BackupService.restoreBackup failed',
          error: rollbackErr,
        );
        throw StateError(
          'Restore failed ($e) AND rollback failed ($rollbackErr). '
          'A known-good copy exists at $preRestorePath — restore it manually.',
        );
      }
      rethrow;
    }
  }

  // ── list / delete ──────────────────────────────────────────────

  /// List backup files in the backups directory (default) with manifest
  /// metadata and cloud-copy status. Fully offline; the cloud status is
  /// read from the local `pending_uploads` table.
  Future<List<BackupMetadata>> listBackups({String? directory}) async {
    final files = await BackupPlatform.listBackupFiles(
      directory: directory,
      prefix: backupFilePrefix,
    );
    final out = <BackupMetadata>[];
    for (final file in files) {
      final name = file.path.split('/').last.split('\\').last;
      BackupManifest? manifest;
      String? note;
      try {
        final v = await verifyBackup(file.path);
        manifest = v.manifest;
        if (!v.valid) {
          note = 'unverified: ${v.reasons.join('; ')}';
        }
      } catch (e, st) {
        // Phase 7: classify + log; the list still just marks it unreadable.
        ErrorBoundary.handleErrorSimple(e, st, tag: 'backup/list-verify');
        note = 'unreadable';
      }
      out.add(
        BackupMetadata(
          path: file.path,
          sizeBytes: file.sizeBytes,
          modifiedAt: file.modifiedAt,
          manifest: manifest,
          cloudStatus: await _cloudStatusFor(name),
          note: note,
        ),
      );
    }
    out.sort((a, b) {
      final ad = a.manifest?.exportedAt;
      final bd = b.manifest?.exportedAt;
      if (ad != null && bd != null) return bd.compareTo(ad);
      return b.modifiedAt.compareTo(a.modifiedAt);
    });
    return out;
  }

  /// Latest `pending_uploads` status for this tenant's cloud copy of
  /// [fileName], or null when no cloud copy was ever enqueued.
  Future<String?> _cloudStatusFor(String fileName) async {
    final destPath = '$_tenantId/backups/$fileName';
    final rows = await _db.customSelect(
      'SELECT status FROM pending_uploads WHERE tenant_id = ? '
      'AND dest_path = ? ORDER BY created_at DESC LIMIT 1',
      variables: [
        Variable.withString(_tenantId),
        Variable.withString(destPath),
      ],
    ).get();
    if (rows.isEmpty) return null;
    return '${rows.first.data['status']}';
  }

  /// Delete a backup. Safety: native paths must resolve INSIDE the
  /// backups directory; web names must be backup-prefixed stored
  /// databases. The live database is never deletable here. Throws
  /// [StateError] on any violation.
  Future<void> deleteBackup(String path) =>
      BackupPlatform.deleteBackupFile(path);

  // ── cloud-copy helpers ─────────────────────────────────────────

  /// Best-effort cloud copy of an EXISTING backup, independent of
  /// [createBackup]'s enqueue flag. Reuses the pending-uploads queue;
  /// the sync engine uploads on the next online window (on web it
  /// exports the backup stored database's bytes at drain time).
  Future<String> enqueueCloudCopy(String backupPath) {
    return BackupPlatform.enqueueCloudCopy(
      db: _db,
      tenantId: _tenantId,
      backupPath: backupPath,
      bucket: cloudBucket,
    );
  }

  /// Human-readable one-liner for UI display.
  static String formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}
