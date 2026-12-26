// SYNC-C3 regression test — backup create → verify → restore round trip.
//
// The audit bug: verifyBackup looked for _backup_manifest in the
// data-table list that deliberately excludes it, so EVERY backup
// failed verification ('manifest_missing') and restore always threw.
// This test runs the real BackupService against a real file-backed
// Drift database in a temp support dir (testSupportDirOverride):
// create a backup, verify it, mutate the live DB, restore, and check
// the backed-up rows are back. It also pins two neighbouring
// always-fail bugs: backing up again after a restore (the live DB
// then carries a manifest table) and tamper detection.

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/backup/backup_service.dart';
import 'package:madrasa_360/data/local/app_database.dart';
import 'package:madrasa_360/data/local/database_provider.dart';

Future<void> _insertQueue(AppDatabase db, String id) {
  return db.customInsert(
    'INSERT INTO sync_queue (operation_id, tenant_id, entity, entity_id,'
    ' operation, payload_json, created_at)'
    " VALUES ('$id','tenant-1','students','s1','create','{}',0)",
  );
}

Future<List<String>> _queueIds(AppDatabase db) async {
  final rows = await db
      .customSelect('SELECT operation_id FROM sync_queue ORDER BY operation_id')
      .get();
  return rows.map((r) => '${r.data['operation_id']}').toList();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('create → verify → restore round trip preserves the data', () async {
    final tmp = await Directory.systemTemp.createTemp('backup_rt_test');
    testSupportDirOverride = tmp.path;
    try {
      final db = await openDatabase();
      await _insertQueue(db, 'op-before-backup');

      final service = BackupService(db: db, tenantId: 'tenant-1');
      final result = await service.createBackup(enqueueCloudCopy: false);
      expect(await File(result.path).exists(), isTrue);
      expect(result.manifest.tenantId, 'tenant-1');
      expect(result.manifest.rowCounts['sync_queue'], 1);

      // SYNC-C3: a backup this service just created MUST verify.
      final verification = await service.verifyBackup(result.path);
      expect(verification.reasons, isEmpty);
      expect(verification.valid, isTrue);
      expect(verification.manifest?.tenantId, 'tenant-1');

      // Mutate the live database after the backup.
      await db.customStatement(
          "DELETE FROM sync_queue WHERE operation_id = 'op-before-backup'");
      await _insertQueue(db, 'op-after-backup');
      expect(await _queueIds(db), ['op-after-backup']);

      // Restore brings the backed-up state back.
      final restored = await service.restoreBackup(
        result.path,
        confirmationToken: BackupService.restoreConfirmationPhrase,
      );
      expect(restored.report.manifest.tenantId, 'tenant-1');
      expect(await File(restored.report.preRestoreCopy).exists(), isTrue);
      expect(await _queueIds(restored.db), ['op-before-backup']);

      // Backing up again after a restore must work too: the restored
      // live DB carries a _backup_manifest table, which used to make
      // the manifest write throw.
      final service2 = BackupService(db: restored.db, tenantId: 'tenant-1');
      final result2 = await service2.createBackup(enqueueCloudCopy: false);
      final verification2 = await service2.verifyBackup(result2.path);
      expect(verification2.valid, isTrue, reason: '${verification2.reasons}');

      // Cross-tenant restore is refused before touching the live DB.
      final foreign = BackupService(db: restored.db, tenantId: 'tenant-2');
      await expectLater(
        foreign.restoreBackup(
          result.path,
          confirmationToken: BackupService.restoreConfirmationPhrase,
        ),
        throwsA(isA<StateError>()),
      );
      expect(await _queueIds(restored.db), ['op-before-backup']);
    } finally {
      testSupportDirOverride = null;
      await closeDatabase();
      await tmp.delete(recursive: true);
    }
  });

  test('tampered backup fails verification with checksum_mismatch', () async {
    final tmp = await Directory.systemTemp.createTemp('backup_tamper_test');
    testSupportDirOverride = tmp.path;
    AppDatabase? tamperDb;
    try {
      final db = await openDatabase();
      await _insertQueue(db, 'op-original');
      final service = BackupService(db: db, tenantId: 'tenant-1');
      final result = await service.createBackup(enqueueCloudCopy: false);

      // Flip a payload byte inside a copy of the backup file.
      final tampered =
          await File(result.path).copy('${result.path}.tampered.db');
      tamperDb = AppDatabase(NativeDatabase(tampered));
      await tamperDb.customStatement(
        "UPDATE sync_queue SET payload_json = '{\"tampered\":true}'",
      );
      await tamperDb.close();
      tamperDb = null;

      final verification = await service.verifyBackup(tampered.path);
      expect(verification.valid, isFalse);
      expect(verification.reasons, contains('checksum_mismatch'));
    } finally {
      await tamperDb?.close();
      testSupportDirOverride = null;
      await closeDatabase();
      await tmp.delete(recursive: true);
    }
  });

  test('a plain database without a manifest is not a valid backup', () async {
    final tmp = await Directory.systemTemp.createTemp('backup_plain_test');
    testSupportDirOverride = tmp.path;
    try {
      final db = await openDatabase();
      await _insertQueue(db, 'op1');
      await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE);');
      final live = File(await databaseFile());
      final plain = await live.copy('${tmp.path}/plain.db');

      final service = BackupService(db: db, tenantId: 'tenant-1');
      final verification = await service.verifyBackup(plain.path);
      expect(verification.valid, isFalse);
      expect(verification.reasons, contains('manifest_missing'));
    } finally {
      testSupportDirOverride = null;
      await closeDatabase();
      await tmp.delete(recursive: true);
    }
  });

  // SYNC-H7: the local DB file is shared by every tenant that signed
  // in on the device. A tenant backup must contain ONLY that tenant,
  // must not claim completeness, and must not enqueue a cloud upload
  // unless explicitly asked.
  test('backup scrubs other tenants and labels scope/completeness', () async {
    final tmp = await Directory.systemTemp.createTemp('backup_scrub_test');
    testSupportDirOverride = tmp.path;
    AppDatabase? copyDb;
    try {
      final db = await openDatabase();
      await _insertQueue(db, 'op-tenant-1');
      await db.customInsert(
        'INSERT INTO sync_queue (operation_id, tenant_id, entity,'
        ' entity_id, operation, payload_json, created_at)'
        " VALUES ('op-tenant-2','tenant-2','students','s9','create',"
        "'{}',0)",
      );

      final service = BackupService(db: db, tenantId: 'tenant-1');
      // Default: no cloud enqueue (opt-in only).
      final result = await service.createBackup();
      expect(result.cloudUploadId, isNull);
      expect(result.manifest.scope, BackupService.scopeTenant);
      expect(result.manifest.completeness, BackupService.completenessLocalOnly);
      expect(result.manifest.rowCounts['sync_queue'], 1,
          reason: 'other tenant row scrubbed before counting');

      final verification = await service.verifyBackup(result.path);
      expect(verification.valid, isTrue, reason: '${verification.reasons}');
      expect(verification.manifest?.scope, 'tenant');

      copyDb = AppDatabase(NativeDatabase(File(result.path)));
      final rows =
          await copyDb.customSelect('SELECT tenant_id FROM sync_queue').get();
      expect(rows.map((r) => r.data['tenant_id']), ['tenant-1']);
      await copyDb.close();
      copyDb = null;

      // Live DB untouched: both tenants still present.
      expect(await _queueIds(db), ['op-tenant-1', 'op-tenant-2']);
    } finally {
      await copyDb?.close();
      testSupportDirOverride = null;
      await closeDatabase();
      await tmp.delete(recursive: true);
    }
  });
}
