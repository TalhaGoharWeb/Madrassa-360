// Wave F (audit N2) — quarantined database registry / notice data /
// guarded restore / explicit delete.
//
// What is real here: SecureWipe registry + scan adoption + restore +
// delete over a real file-backed Drift database in a temp support dir.
// A second quarantine must not orphan the first; restore must refuse
// over unsynced current work unless confirmed, and even then park the
// current database; delete removes file + registry entry.

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/security/secure_wipe.dart';
import 'package:madrasa_360/data/local/app_database.dart';
import 'package:madrasa_360/data/local/database_provider.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _insertQueue(AppDatabase db, String id) {
  return db.customInsert(
    'INSERT INTO sync_queue (operation_id, tenant_id, entity, entity_id,'
    ' operation, payload_json, created_at, sync_status)'
    " VALUES ('$id','t1','students','s1','create','{}',0,'pending')",
  );
}

Future<List<String>> _queueIds(AppDatabase db) async {
  final rows = await db
      .customSelect('SELECT operation_id FROM sync_queue ORDER BY 1')
      .get();
  return rows.map((r) => '${r.data['operation_id']}').toList();
}

Ref _refOf(ProviderContainer container) {
  final capture = Provider<Ref>((ref) => ref);
  return container.read(capture);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'),
    (call) async => Directory.systemTemp.path,
  );
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
    const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
    (call) async => call.method == 'readAll' ? <String, String>{} : null,
  );

  late Directory tmp;
  late ProviderContainer container;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('wave_f_quarantine_test');
    testSupportDirOverride = tmp;
    container = ProviderContainer();
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() async {
    container.dispose();
    testSupportDirOverride = null;
    await closeDatabase();
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  Directory backupsDir() =>
      Directory(p.join(tmp.path, 'Madrassa360', 'backups'));

  test('registry round-trip keeps every entry with its metadata', () async {
    final dir = backupsDir();
    await dir.create(recursive: true);
    final a = File(p.join(dir.path, 'madrassa360-quarantine-aaaa-1.db'));
    final b = File(p.join(dir.path, 'madrassa360-quarantine-bbbb-2.db'));
    await a.writeAsString('a');
    await b.writeAsString('b');

    await SecureWipe.registerQuarantine(QuarantinedDatabase(
      path: a.path,
      previousUserId: 'user-a',
      unsyncedCount: 3,
      quarantinedAt: DateTime.utc(2026, 12, 1),
      reason: QuarantineReason.accountSwitch,
    ));
    await SecureWipe.registerQuarantine(QuarantinedDatabase(
      path: b.path,
      previousUserId: 'user-b',
      unsyncedCount: 7,
      quarantinedAt: DateTime.utc(2026, 12, 10),
      reason: QuarantineReason.accountSwitch,
    ));

    final entries = await SecureWipe.listQuarantined();
    expect(entries, hasLength(2));
    // Newest first.
    expect(entries.first.path, b.path);
    expect(entries.first.previousUserId, 'user-b');
    expect(entries.first.unsyncedCount, 7);
    expect(entries.last.path, a.path);
    expect(entries.last.unsyncedCount, 3);
    expect(entries.last.reason, QuarantineReason.accountSwitch);
  });

  test('scan adopts stranded + wipe-failed files and legacy keys', () async {
    // A real DB parked before the registry existed (audit N2 stranded
    // file), a wipe-failed rename, and legacy single keys pointing at
    // the first with its count.
    final db = await openDatabase();
    await _insertQueue(db, 'op-stranded');
    final stranded = await quarantineAndReopenDatabase(label: 'olduser1');
    final dir = backupsDir();
    final wipeFailed = File(p.join(dir.path, 'madrassa360-wipe-failed-123.db'));
    await stranded.copy(wipeFailed.path);
    SharedPreferences.setMockInitialValues({
      SecureWipe.quarantinePathKey: stranded.path,
      SecureWipe.quarantineCountKey: 1,
    });

    final entries = await SecureWipe.listQuarantined();
    expect(entries.map((e) => e.path),
        containsAll([stranded.path, wipeFailed.path]));
    final adopted = entries.firstWhere((e) => e.path == stranded.path);
    expect(adopted.unsyncedCount, 1); // from legacy count key
    expect(adopted.reason, QuarantineReason.accountSwitch);
    final failed = entries.firstWhere((e) => e.path == wipeFailed.path);
    expect(failed.reason, QuarantineReason.wipeFailed);
    expect(failed.unsyncedCount, -1); // unknown, never invented
  });

  test('second quarantine keeps the first (no orphan, no overwrite)', () async {
    var db = await openDatabase();
    await _insertQueue(db, 'op-first-user');
    final first = await SecureWipe.quarantineOnAccountSwitch(
      _refOf(container),
      previousUserId: 'user-1111',
      unsyncedCount: 1,
    );
    expect(first, isNotNull);

    db = await openDatabase();
    await _insertQueue(db, 'op-second-user');
    final second = await SecureWipe.quarantineOnAccountSwitch(
      _refOf(container),
      previousUserId: 'user-2222',
      unsyncedCount: 1,
    );
    expect(second, isNotNull);
    expect(second, isNot(first));
    expect(await File(first!).exists(), isTrue);
    expect(await File(second!).exists(), isTrue);

    final entries = await SecureWipe.listQuarantined();
    expect(entries.map((e) => e.path), containsAll([first, second]));

    // First user's work is still intact in the first parked file.
    final parked = AppDatabase(NativeDatabase(File(first)));
    try {
      expect(await _queueIds(parked), ['op-first-user']);
    } finally {
      await parked.close();
    }
  });

  test('delete removes file, companions and registry entry', () async {
    final db = await openDatabase();
    await _insertQueue(db, 'op-delete-me');
    final parked = await SecureWipe.quarantineOnAccountSwitch(
      _refOf(container),
      previousUserId: 'user-del1',
      unsyncedCount: 1,
    );
    expect(parked, isNotNull);
    // A WAL companion holding rows must go too (plaintext retention).
    await File('$parked-wal').writeAsString('wal-bytes');
    SharedPreferences.setMockInitialValues({
      SecureWipe.quarantinePathKey: parked!,
      SecureWipe.quarantineCountKey: 1,
    });
    // Re-register after the prefs reset above.
    await SecureWipe.registerQuarantine(QuarantinedDatabase(
      path: parked,
      previousUserId: 'user-del1',
      unsyncedCount: 1,
      quarantinedAt: DateTime.now().toUtc(),
      reason: QuarantineReason.accountSwitch,
    ));

    final entry = (await SecureWipe.listQuarantined()).single;
    expect(await SecureWipe.deleteQuarantined(entry), isTrue);
    expect(await File(parked).exists(), isFalse);
    expect(await File('$parked-wal').exists(), isFalse);
    expect(await SecureWipe.listQuarantined(), isEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(SecureWipe.quarantinePathKey), isNull);
  });

  test('restore refuses over unsynced current work, changes nothing', () async {
    var db = await openDatabase();
    await _insertQueue(db, 'op-parked');
    final parked = await SecureWipe.quarantineOnAccountSwitch(
      _refOf(container),
      previousUserId: 'user-old1',
      unsyncedCount: 1,
    );
    db = await openDatabase();
    await _insertQueue(db, 'op-current-unsynced');

    final entry = (await SecureWipe.listQuarantined()).single;
    final outcome = await SecureWipe.restoreQuarantined(
      entry,
      currentDatabase: await openDatabase(),
      stopSync: () {},
      invalidateDatabase: () {},
    );

    expect(outcome.status, QuarantineRestoreStatus.refusedUnsynced);
    expect(outcome.currentUnsynced?.total, 1);
    // Live database untouched, parked file untouched.
    expect(await _queueIds(await openDatabase()), ['op-current-unsynced']);
    expect(await File(parked!).exists(), isTrue);
    expect(await SecureWipe.listQuarantined(), hasLength(1));
  });

  test('confirmed restore parks current DB first, then restores', () async {
    var db = await openDatabase();
    await _insertQueue(db, 'op-parked');
    final parked = await SecureWipe.quarantineOnAccountSwitch(
      _refOf(container),
      previousUserId: 'user-old1',
      unsyncedCount: 1,
    );
    db = await openDatabase();
    await _insertQueue(db, 'op-current-unsynced');

    final entry = (await SecureWipe.listQuarantined()).single;
    final outcome = await SecureWipe.restoreQuarantined(
      entry,
      currentDatabase: await openDatabase(),
      stopSync: () {},
      invalidateDatabase: () {},
      confirmedOverUnsynced: true,
    );

    expect(outcome.status, QuarantineRestoreStatus.restored,
        reason: '${outcome.failure}');
    // Parked data is live now.
    expect(await _queueIds(await openDatabase()), ['op-parked']);
    // Restored file deleted (no second plaintext copy), entry gone.
    expect(await File(parked!).exists(), isFalse);
    // Current DB was parked + registered, not destroyed.
    expect(outcome.parkedCurrentPath, isNotNull);
    expect(await File(outcome.parkedCurrentPath!).exists(), isTrue);
    final entries = await SecureWipe.listQuarantined();
    expect(entries, hasLength(1));
    expect(entries.single.path, outcome.parkedCurrentPath);
    expect(entries.single.reason, QuarantineReason.preRestore);
    expect(entries.single.unsyncedCount, 1);
    final parkedCurrent =
        AppDatabase(NativeDatabase(File(outcome.parkedCurrentPath!)));
    try {
      expect(await _queueIds(parkedCurrent), ['op-current-unsynced']);
    } finally {
      await parkedCurrent.close();
    }
  });

  test('restore with empty current DB needs no confirmation', () async {
    final db = await openDatabase();
    await _insertQueue(db, 'op-only-parked');
    await SecureWipe.quarantineOnAccountSwitch(
      _refOf(container),
      previousUserId: 'user-old1',
      unsyncedCount: 1,
    );
    await openDatabase(); // fresh, empty

    final entry = (await SecureWipe.listQuarantined()).single;
    final outcome = await SecureWipe.restoreQuarantined(
      entry,
      currentDatabase: await openDatabase(),
      stopSync: () {},
      invalidateDatabase: () {},
    );
    expect(outcome.status, QuarantineRestoreStatus.restored,
        reason: '${outcome.failure}');
    expect(await _queueIds(await openDatabase()), ['op-only-parked']);
  });
}
