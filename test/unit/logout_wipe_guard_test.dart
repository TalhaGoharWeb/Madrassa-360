// SYNC-C1 + WIN-H3 regression tests — logout / session-expiry wipe guard.
//
// What is real here:
//   * shouldWipeOnSignedOut / accountSwitchAction /
//     logoutNeedsUnsyncedWarning — the exact pure decisions
//     AuthNotifier and the logout guard run;
//   * countUnsyncedWork over a real in-memory Drift database with
//     queue/conflict/upload rows in every status;
//   * SecureWipe.wipeOnSignOut / quarantineOnAccountSwitch over a real
//     file-backed database in a temp support dir: backups and logs
//     must survive (WIN-H3), branding must not, quarantined rows must
//     still be readable in the parked file.

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/security/secure_wipe.dart';
import 'package:madrasa_360/data/local/app_database.dart';
import 'package:madrasa_360/data/local/database_provider.dart';
import 'package:madrasa_360/presentation/screens/auth/logout_guard.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _insertQueue(AppDatabase db, String id, String status) {
  return db.customInsert(
    'INSERT INTO sync_queue (operation_id, tenant_id, entity, entity_id,'
    ' operation, payload_json, created_at, sync_status)'
    " VALUES ('$id','t1','students','s1','create','{}',0,'$status')",
  );
}

Future<int> _queueCount(AppDatabase db) async {
  final rows =
      await db.customSelect('SELECT COUNT(*) AS n FROM sync_queue').get();
  return (rows.first.data['n'] as num).toInt();
}

/// A Ref for SecureWipe, captured from a throwaway provider.
Ref _refOf(ProviderContainer container) {
  final capture = Provider<Ref>((ref) => ref);
  return container.read(capture);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // SecureWipe clears the disk image cache, whose file system asks
  // path_provider for a temp dir; answer with a scratch path.
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'),
    (call) async => Directory.systemTemp.path,
  );
  // SecureWipe also clears teacher-PIN hashes from secure storage
  // (Wave D); answer with an empty store.
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
    const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
    (call) async => call.method == 'readAll' ? <String, String>{} : null,
  );

  TestWidgetsFlutterBinding.ensureInitialized();

  group('SYNC-C1 wipe policy (pure decisions)', () {
    test('only explicit logout wipes; expiry/cold-start never do', () {
      expect(shouldWipeOnSignedOut(explicitLogout: true), isTrue);
      expect(shouldWipeOnSignedOut(explicitLogout: false), isFalse);
    });

    test('logout guard warns on any unsynced work or unknown count', () {
      expect(logoutNeedsUnsyncedWarning(const UnsyncedWork.zero()), isFalse);
      expect(
        logoutNeedsUnsyncedWarning(
          const UnsyncedWork(queue: 1, conflicts: 0, uploads: 0),
        ),
        isTrue,
      );
      expect(
        logoutNeedsUnsyncedWarning(
          const UnsyncedWork(queue: 0, conflicts: 2, uploads: 0),
        ),
        isTrue,
      );
      expect(
        logoutNeedsUnsyncedWarning(
          const UnsyncedWork(queue: 0, conflicts: 0, uploads: 3),
        ),
        isTrue,
      );
      // Count failed (null) must warn, never wipe blind.
      expect(logoutNeedsUnsyncedWarning(null), isTrue);
    });

    test('account switch wipes only when nothing is unsynced', () {
      expect(
        accountSwitchAction(const UnsyncedWork.zero()),
        AccountSwitchAction.wipe,
      );
      expect(
        accountSwitchAction(
          const UnsyncedWork(queue: 5, conflicts: 0, uploads: 0),
        ),
        AccountSwitchAction.quarantine,
      );
      expect(accountSwitchAction(null), AccountSwitchAction.quarantine);
    });

    test('Urdu breakdown lists only non-zero parts with counts', () {
      final lines = unsyncedBreakdownUrdu(
        const UnsyncedWork(queue: 12, conflicts: 0, uploads: 2),
      );
      expect(lines, hasLength(2));
      expect(lines.first, contains('12'));
      expect(lines.last, contains('2'));
      expect(unsyncedBreakdownUrdu(const UnsyncedWork.zero()), isEmpty);
    });
  });

  test('countUnsyncedWork counts queue + conflicts + uploads, all tenants',
      () async {
    final db = AppDatabase(NativeDatabase.memory());
    try {
      await _insertQueue(db, 'op-pending', 'pending');
      await _insertQueue(db, 'op-failed', 'failed');
      await _insertQueue(db, 'op-dead', 'dead_letter');
      await _insertQueue(db, 'op-done', 'done'); // synced: not counted
      await db.customInsert(
        'INSERT INTO sync_conflicts (tenant_id, entity, entity_id,'
        ' local_payload_json, server_payload_json, created_at, resolved)'
        " VALUES ('t2','payments','p1','{}','{}',0,0)",
      );
      await db.customInsert(
        'INSERT INTO sync_conflicts (tenant_id, entity, entity_id,'
        ' local_payload_json, server_payload_json, created_at, resolved)'
        " VALUES ('t1','payments','p2','{}','{}',0,1)", // resolved
      );
      await db.customInsert(
        'INSERT INTO pending_uploads (id, tenant_id, op, bucket,'
        ' dest_path, status, created_at)'
        " VALUES ('up1','t1','upload','b','t1/x.png','pending',0)",
      );
      await db.customInsert(
        'INSERT INTO pending_uploads (id, tenant_id, op, bucket,'
        ' dest_path, status, created_at)'
        " VALUES ('up2','t1','upload','b','t1/y.png','done',0)",
      );

      final work = await countUnsyncedWork(db);
      expect(work.queue, 3);
      expect(work.conflicts, 1);
      expect(work.uploads, 1);
      expect(work.total, 5);
      expect(work.isEmpty, isFalse);
    } finally {
      await db.close();
    }
  });

  test('explicit wipe preserves backups + logs, deletes branding + rows',
      () async {
    final tmp = await Directory.systemTemp.createTemp('wipe_guard_test');
    testSupportDirOverride = tmp.path;
    final container = ProviderContainer();
    try {
      SharedPreferences.setMockInitialValues({
        'auth_last_user_id': 'user-1',
        'update_dismissed_version': '9.9.9',
      });
      final db = await openDatabase();
      await _insertQueue(db, 'op1', 'pending');
      expect(await _queueCount(db), 1);

      final root = Directory(p.join(tmp.path, 'Madrassa360'));
      final backupFile =
          File(p.join(root.path, 'backups', 'madrassa360-backup-t1-x.db'));
      await backupFile.create(recursive: true);
      await backupFile.writeAsString('backup-bytes');
      final logFile = File(p.join(root.path, 'logs', 'app.log'));
      await logFile.create(recursive: true);
      await logFile.writeAsString('log-bytes');
      final brandingFile =
          File(p.join(root.path, 'branding', 't1', 'logo.png'));
      await brandingFile.create(recursive: true);
      await brandingFile.writeAsString('logo');

      final outcome = await SecureWipe.wipeOnSignOut(_refOf(container));
      // WIN-H3: a clean wipe reports complete — and only then.
      expect(outcome.complete, isTrue, reason: '$outcome');

      // WIN-H3: backups and logs survive a sign-out wipe.
      expect(await backupFile.exists(), isTrue);
      expect(await backupFile.readAsString(), 'backup-bytes');
      expect(await logFile.exists(), isTrue);
      // Tenant caches do not survive.
      expect(await brandingFile.exists(), isFalse);
      // Fresh database exists and holds no rows.
      final fresh = await openDatabase();
      expect(await _queueCount(fresh), 0);
      expect(await File(await databaseFile()).exists(), isTrue);
      // Prefs: auth state gone, allowlisted UI key kept.
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('auth_last_user_id'), isNull);
      expect(prefs.getString('update_dismissed_version'), '9.9.9');
    } finally {
      container.dispose();
      testSupportDirOverride = null;
      await closeDatabase();
      await tmp.delete(recursive: true);
    }
  });

  test('account-switch quarantine parks the DB with its unsynced rows',
      () async {
    final tmp = await Directory.systemTemp.createTemp('quarantine_test');
    testSupportDirOverride = tmp.path;
    final container = ProviderContainer();
    AppDatabase? parkedDb;
    try {
      SharedPreferences.setMockInitialValues({});
      final db = await openDatabase();
      await _insertQueue(db, 'op-offline-register', 'pending');

      final root = Directory(p.join(tmp.path, 'Madrassa360'));
      final uploadFile = File(p.join(root.path, 'uploads', 't1', 'photo.png'));
      await uploadFile.create(recursive: true);
      await uploadFile.writeAsString('photo');

      final parkedPath = await SecureWipe.quarantineOnAccountSwitch(
        _refOf(container),
        previousUserId: 'user-1234-abcd',
      );

      expect(parkedPath, isNotNull);
      expect(p.basename(parkedPath!), contains('madrassa360-quarantine-'));
      expect(p.dirname(parkedPath), endsWith('backups'));
      expect(await File(parkedPath).exists(), isTrue);
      // Staged uploads stay so the parked queue remains recoverable.
      expect(await uploadFile.exists(), isTrue);
      // The new session starts from a fresh, empty database.
      final fresh = await openDatabase();
      expect(await _queueCount(fresh), 0);
      // The previous user's offline work is intact in the parked file.
      parkedDb = AppDatabase(NativeDatabase(File(parkedPath)));
      expect(await _queueCount(parkedDb), 1);
    } finally {
      await parkedDb?.close();
      container.dispose();
      testSupportDirOverride = null;
      await closeDatabase();
      await tmp.delete(recursive: true);
    }
  });
}
