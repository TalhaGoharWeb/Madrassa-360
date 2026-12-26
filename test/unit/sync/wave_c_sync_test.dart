// Wave C sync regressions (deep audit 2026-12-13, Area 5 Mediums/Lows):
//
//   * clock-skew LWW — a device clock hours ahead must not full-row
//     overwrite newer server work; server_time (084) corrects the
//     local edit time onto the server clock, untrusted times park.
//   * claim lease strand — an expired in_progress claim is reclaimed
//     and pushed by the next cycle (2-minute lease + heartbeat).
//   * backoff jitter/cap — pure bounds.
//   * resolved conflicts cleanup — old resolved rows purged,
//     unresolved/recent kept.
//   * Drift schema evolution — user_version read, downgrade refused
//     with the file untouched, pre-migration backup copied.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/sync/sync_engine.dart';
import 'package:madrasa_360/data/local/app_database.dart' as adb;
import 'package:madrasa_360/data/local/database_provider.dart';

class _FakeTransport implements SyncTransport {
  final List<Map<String, Object?>> applyCalls = [];
  Future<Map<String, dynamic>?> Function(Map<String, Object?>)? onApply;

  @override
  Future<Map<String, dynamic>?> applyOp(Map<String, Object?> params) async {
    applyCalls.add(params);
    if (onApply != null) return onApply!(params);
    return {'ok': true, 'new_revision': 1};
  }

  @override
  Future<ServerRowFetch> fetchRow(String t, String tenant, String id) async =>
      const ServerRowAbsent();

  @override
  Future<List<Map<String, dynamic>>> fetchLivePage({
    required String table,
    required String tenantId,
    required int afterVersion,
    required int limit,
  }) async =>
      [];

  @override
  Future<List<Map<String, dynamic>>> fetchTombstonePage({
    required String table,
    required String tenantId,
    required int afterVersion,
    required int limit,
  }) async =>
      [];
}

adb.AppDatabase _db() {
  final db = adb.AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  return db;
}

SyncEngine _engine(adb.AppDatabase db, _FakeTransport t) => SyncEngine(
      db: db,
      tenantId: 't1',
      transport: t,
      isOnlineOverride: () async => true,
    );

Future<void> _enqueueStudent(
  adb.AppDatabase db, {
  required String updatedAt,
}) async {
  final payload = {
    'id': 's1',
    'tenant_id': 't1',
    'name': 'Local Name',
    'updated_at': updatedAt,
  };
  await db.transaction(() async {
    await SyncEngine.writeLocalRow(db,
        table: 'students',
        id: 's1',
        tenantId: 't1',
        indexed: const {'name': 'Local Name'},
        data: payload);
    await SyncQueue.enqueue(db,
        tenantId: 't1',
        entity: 'students',
        entityId: 's1',
        operation: 'update',
        payload: payload,
        baseRevision: 1);
  });
}

void main() {
  group('clock-skew correction (pure)', () {
    test('device 6h ahead: raw-newer local edit is really older -> park', () {
      // Server edit 10:00 server time. Local edit stamped 15:00 by a
      // clock 6h ahead = 09:00 server time — BEFORE the server edit.
      final decision = decideNormalConflict(
        serverUpdatedAt: DateTime.utc(2026, 12, 13, 10),
        localUpdatedAt: DateTime.utc(2026, 12, 13, 15),
        serverNow: DateTime.utc(2026, 12, 13, 12),
        localNow: DateTime.utc(2026, 12, 13, 18), // +6h skew
      );
      expect(decision, NormalConflictDecision.takeServer);
    });

    test('device 6h behind: truly-newer local edit still rebases', () {
      // Local stamped 05:00 by a clock 6h behind = 11:00 server time,
      // after the 10:00 server edit.
      final decision = decideNormalConflict(
        serverUpdatedAt: DateTime.utc(2026, 12, 13, 10),
        localUpdatedAt: DateTime.utc(2026, 12, 13, 5),
        serverNow: DateTime.utc(2026, 12, 13, 12),
        localNow: DateTime.utc(2026, 12, 13, 6), // -6h skew
      );
      expect(decision, NormalConflictDecision.rebaseAndRetry);
    });

    test('corrected local time in the future -> untrusted -> park', () {
      // Clock was changed between edit and push (or stamp fabricated):
      // corrected edit time is after server now + tolerance.
      expect(
        correctLocalTime(
          localUpdatedAt: DateTime.utc(2026, 12, 14),
          serverNow: DateTime.utc(2026, 12, 13, 12),
          localNow: DateTime.utc(2026, 12, 13, 12),
        ),
        isNull,
      );
    });

    test('attendance: skewed clock cannot discard the server mark', () {
      expect(
        decideAttendanceMerge(
          localStatus: 'present',
          serverStatus: 'absent',
          localUpdatedAt: DateTime.utc(2026, 12, 13, 15),
          serverUpdatedAt: DateTime.utc(2026, 12, 13, 10),
          serverNow: DateTime.utc(2026, 12, 13, 12),
          localNow: DateTime.utc(2026, 12, 13, 18),
        ),
        AttendanceMergeDecision.takeServer,
      );
    });
  });

  group('clock-skew (engine, real conflict path)', () {
    test('skewed-ahead device parks; server row NOT overwritten', () async {
      final db = _db();
      final transport = _FakeTransport();
      final serverNow = DateTime.now().toUtc();
      // Server edited 1h ago (server clock). Local payload stamped
      // 5h in the future by a skewed clock; server_time exposes it:
      // corrected local edit = serverNow-1h... use +6h skew framing:
      // local stamp = serverNow+5h, device now = serverNow+6h is not
      // what the engine samples (it samples real now), so instead
      // stamp the payload far future: corrected stays future ->
      // untrusted -> park. Either way: no rebase retry may fire.
      transport.onApply = (params) async => {
            'ok': false,
            'reason': 'conflict',
            'server_revision': 5,
            'server_row': {
              'id': 's1',
              'tenant_id': 't1',
              'name': 'Server Name',
              'revision': 5,
              'updated_at': serverNow
                  .subtract(const Duration(hours: 1))
                  .toIso8601String(),
            },
            'financial': false,
            'server_time': serverNow.toIso8601String(),
          };
      await _enqueueStudent(db,
          updatedAt: serverNow.add(const Duration(hours: 5)).toIso8601String());

      await _engine(db, transport).pushOnce();

      expect(transport.applyCalls, hasLength(1),
          reason: 'no rebase retry may overwrite the server row');
      final q = await db
          .customSelect('SELECT sync_status FROM sync_queue LIMIT 1')
          .get();
      expect(q.first.data['sync_status'], 'dead_letter');
      final c = await db
          .customSelect(
              'SELECT local_payload_json FROM sync_conflicts WHERE resolved = 0')
          .get();
      expect(c, hasLength(1));
      final payload = jsonDecode(c.first.data['local_payload_json'] as String)
          as Map<String, dynamic>;
      expect(payload['_reason'], 'server_newer_or_time_untrusted');
    });

    test('provably newer local edit rebases once and succeeds', () async {
      final db = _db();
      final transport = _FakeTransport();
      final serverNow = DateTime.now().toUtc();
      var calls = 0;
      transport.onApply = (params) async {
        calls++;
        if (calls == 1) {
          return {
            'ok': false,
            'reason': 'conflict',
            'server_revision': 5,
            'server_row': {
              'id': 's1',
              'tenant_id': 't1',
              'name': 'Server Name',
              'revision': 5,
              'updated_at': serverNow
                  .subtract(const Duration(hours: 2))
                  .toIso8601String(),
            },
            'financial': false,
            'server_time': serverNow.toIso8601String(),
          };
        }
        // Rebase retry must carry the fresh base revision.
        expect(params['p_base_revision'], 5);
        return {'ok': true, 'new_revision': 6};
      };
      await _enqueueStudent(db,
          updatedAt:
              serverNow.subtract(const Duration(hours: 1)).toIso8601String());

      await _engine(db, transport).pushOnce();

      expect(calls, 2);
      final q = await db
          .customSelect('SELECT sync_status FROM sync_queue LIMIT 1')
          .get();
      expect(q.first.data['sync_status'], 'done');
    });
  });

  group('claim lease reclaim', () {
    test('expired in_progress claim is reclaimed and pushed next cycle',
        () async {
      final db = _db();
      final transport = _FakeTransport();
      await _enqueueStudent(db,
          updatedAt: DateTime.now().toUtc().toIso8601String());
      // Simulate a process that died mid-push: claimed, lease lapsed.
      final past = DateTime.now().toUtc().millisecondsSinceEpoch - 1000;
      await db.customUpdate(
        "UPDATE sync_queue SET sync_status = 'in_progress', "
        'next_retry_at = ?',
        variables: [Variable.withInt(past)],
      );

      await _engine(db, transport).pushOnce();

      expect(transport.applyCalls, hasLength(1));
      final q = await db
          .customSelect('SELECT sync_status FROM sync_queue LIMIT 1')
          .get();
      expect(q.first.data['sync_status'], 'done');
    });
  });

  group('backoff jitter/cap (pure)', () {
    test('delay stays in [base/2, base] and caps at 10 minutes', () {
      expect(backoffDelayMs(1, 0), 2500);
      expect(backoffDelayMs(1, 1), 5000);
      expect(backoffDelayMs(2, 0.5), 7500);
      expect(backoffDelayMs(20, 1), 10 * 60 * 1000);
      expect(backoffDelayMs(20, 0), 5 * 60 * 1000);
      // Out-of-range jitter fractions clamp instead of exploding.
      expect(backoffDelayMs(1, 99), 5000);
      expect(backoffDelayMs(1, -1), 2500);
    });
  });

  group('resolved conflicts cleanup', () {
    test('old resolved purged; recent resolved + unresolved kept', () async {
      final db = _db();
      final transport = _FakeTransport();
      final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
      final oldMs = nowMs - const Duration(days: 40).inMilliseconds;
      Future<void> insert(int resolved, int resolvedAtMs) => db.customInsert(
            'INSERT INTO sync_conflicts (tenant_id, entity, entity_id, '
            'local_payload_json, server_payload_json, server_revision, '
            'created_at, resolved) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
            variables: [
              Variable.withString('t1'),
              Variable.withString('students'),
              Variable.withString('s$resolved-$resolvedAtMs'),
              Variable.withString(jsonEncode({'_resolved_at': resolvedAtMs})),
              Variable.withString(''),
              Variable.withInt(1),
              Variable.withInt(resolvedAtMs),
              Variable.withInt(resolved),
            ],
          );
      await insert(1, oldMs); // purge
      await insert(1, nowMs); // keep (recent)
      await insert(0, oldMs); // keep (unresolved, however old)

      await _engine(db, transport).syncNow();

      final rows = await db
          .customSelect('SELECT resolved FROM sync_conflicts ORDER BY id')
          .get();
      expect(rows.map((r) => r.data['resolved']), [1, 0]);
    });
  });

  group('Drift schema evolution guard', () {
    List<int> header(int userVersion) {
      final bytes = Uint8List(100);
      bytes.setAll(0, 'SQLite format 3'.codeUnits);
      ByteData.sublistView(bytes).setUint32(60, userVersion);
      return bytes;
    }

    test('sqliteUserVersion reads header; rejects non-SQLite', () {
      expect(sqliteUserVersion(header(4)), 4);
      expect(sqliteUserVersion(header(99)), 99);
      expect(sqliteUserVersion([1, 2, 3]), isNull);
      expect(sqliteUserVersion(Uint8List(100)), isNull);
    });

    test('decideDatabaseOpen: fresh/same open, older backup, newer refuse', () {
      expect(decideDatabaseOpen(null, 4), DatabaseOpenAction.open);
      expect(decideDatabaseOpen(0, 4), DatabaseOpenAction.open);
      expect(decideDatabaseOpen(4, 4), DatabaseOpenAction.open);
      expect(decideDatabaseOpen(3, 4), DatabaseOpenAction.backupThenOpen);
      expect(decideDatabaseOpen(5, 4), DatabaseOpenAction.refuseDowngrade);
    });

    test('downgrade refused, file byte-identical afterwards', () async {
      final dir = await Directory.systemTemp.createTemp('wave_c_db');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/madrassa360.db');
      await file.writeAsBytes(header(99));
      await expectLater(
        guardDatabaseOpen(file.path),
        throwsA(isA<DatabaseDowngradeException>()),
      );
      expect(await file.readAsBytes(), header(99));
    });

    test('upgrade copies a pre-migration backup first', () async {
      final dir = await Directory.systemTemp.createTemp('wave_c_db');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/madrassa360.db');
      await file.writeAsBytes(header(3));
      await guardDatabaseOpen(file.path);
      final backups = await Directory('${dir.path}/backups')
          .list()
          .where((e) => e.path.contains('pre-migration-v3-to-v'))
          .toList();
      expect(backups, hasLength(1));
      expect(await File(backups.first.path).readAsBytes(), header(3));
      // Original untouched by the guard itself.
      expect(await file.readAsBytes(), header(3));
    });
  });
}
