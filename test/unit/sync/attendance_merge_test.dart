// REG-P2-055 — attendance multi-device merge rule.
//
// Implementation files under test:
//   lib/core/sync/sync_engine.dart  (decideAttendanceMerge,
//                                    SyncEngine._handleConflict attendance
//                                    branch)
//
// What is real here:
//   * decideAttendanceMerge — the EXACT pure function the engine calls
//     inside _handleConflict for entity == 'attendance' (annotated
//     @visibleForTesting for this purpose). Every branch is pinned.
//   * The engine branch itself — executed against a REAL in-memory Drift
//     database with an injected FakeSyncTransport: same-status converge,
//     server-newer take-server, local-newer rebase+retry, and the
//     still-conflicting park-for-review path that the conflict review UI
//     (REG-P1-003) surfaces.

import 'dart:convert';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/sync/sync_engine.dart';
import 'package:madrasa_360/data/local/app_database.dart' as adb;

adb.AppDatabase _openTestDb() {
  final db = adb.AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  return db;
}

/// Scriptable fake for [SyncTransport] (same shape as the offline
/// transitions test's fake — records every apply call).
class _FakeSyncTransport implements SyncTransport {
  final List<Map<String, Object?>> applyCalls = [];

  Future<Map<String, dynamic>?> Function(Map<String, Object?> params)? onApply;
  Future<ServerRowFetch> Function(String table, String tenantId, String id)?
      onFetchRow;

  @override
  Future<Map<String, dynamic>?> applyOp(Map<String, Object?> params) async {
    applyCalls.add(params);
    if (onApply != null) return onApply!(params);
    return {'ok': true, 'new_revision': 1};
  }

  @override
  Future<ServerRowFetch> fetchRow(
      String table, String tenantId, String id) async {
    if (onFetchRow != null) return onFetchRow!(table, tenantId, id);
    return const ServerRowAbsent();
  }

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

const _t0 = '2026-12-10T08:00:00Z';
const _t1 = '2026-12-10T09:00:00Z';

Map<String, dynamic> _attendancePayload({
  required String status,
  required String updatedAt,
}) =>
    {
      'id': 'att-1',
      'tenant_id': 't1',
      'student_id': 's1',
      'class_id': 'c1',
      'date': '2026-12-10',
      'status': status,
      'updated_at': updatedAt,
    };

Map<String, dynamic> _serverRow({
  required String status,
  required String updatedAt,
}) =>
    {
      ..._attendancePayload(status: status, updatedAt: updatedAt),
      'revision': 5,
    };

Future<void> _enqueueAttendanceMark(
  adb.AppDatabase db, {
  required String status,
  required String updatedAt,
}) async {
  await db.transaction(() async {
    await SyncEngine.writeLocalRow(
      db,
      table: 'attendance_records',
      id: 'att-1',
      tenantId: 't1',
      indexed: {
        'student_id': 's1',
        'class_id': 'c1',
        'date': '2026-12-10',
        'status': status,
      },
      data: _attendancePayload(status: status, updatedAt: updatedAt),
    );
    await SyncQueue.enqueue(
      db,
      tenantId: 't1',
      entity: 'attendance',
      entityId: 'att-1',
      operation: 'update',
      payload: _attendancePayload(status: status, updatedAt: updatedAt),
      baseRevision: 1,
    );
  });
}

Future<String?> _queueStatus(adb.AppDatabase db) async {
  final rows = await db.customSelect(
    'SELECT sync_status FROM sync_queue WHERE entity_id = ? LIMIT 1',
    variables: [Variable.withString('att-1')],
  ).get();
  if (rows.isEmpty) return null;
  return '${rows.first.data['sync_status']}';
}

Future<int> _conflictCount(adb.AppDatabase db) async {
  final rows = await db.customSelect(
    "SELECT COUNT(*) AS n FROM sync_conflicts WHERE entity = 'attendance' "
    'AND resolved = 0',
    variables: const [],
  ).get();
  return (rows.first.data['n'] as num).toInt();
}

Future<List<String>> _localIds(adb.AppDatabase db) async {
  final rows = await db.customSelect(
    'SELECT id FROM attendance_records ORDER BY id',
    variables: const [],
  ).get();
  return [for (final r in rows) '${r.data['id']}'];
}

Future<String?> _localStatus(adb.AppDatabase db) async {
  final rows = await db.customSelect(
    'SELECT status FROM attendance_records WHERE id = ? LIMIT 1',
    variables: [Variable.withString('att-1')],
  ).get();
  if (rows.isEmpty) return null;
  return '${rows.first.data['status']}';
}

void main() {
  group('decideAttendanceMerge — pure merge rule (REG-P2-055, Wave C)', () {
    final now = DateTime.utc(2026, 12, 10, 10); // serverNow == localNow
    test('same status -> sameMark (both devices agree)', () {
      expect(
        decideAttendanceMerge(
          localStatus: 'present',
          serverStatus: 'present',
          localUpdatedAt: DateTime.utc(2026, 12, 10, 8),
          serverUpdatedAt: DateTime.utc(2026, 12, 10, 9),
        ),
        AttendanceMergeDecision.sameMark,
      );
    });

    test('same status is case-insensitive', () {
      expect(
        decideAttendanceMerge(
          localStatus: 'Present',
          serverStatus: 'present',
          localUpdatedAt: DateTime.utc(2026, 12, 10, 8),
          serverUpdatedAt: DateTime.utc(2026, 12, 10, 8),
        ),
        AttendanceMergeDecision.sameMark,
      );
    });

    test('different status, server newer -> takeServer', () {
      expect(
        decideAttendanceMerge(
          localStatus: 'present',
          serverStatus: 'absent',
          localUpdatedAt: DateTime.utc(2026, 12, 10, 8),
          serverUpdatedAt: DateTime.utc(2026, 12, 10, 9),
          serverNow: now,
          localNow: now,
        ),
        AttendanceMergeDecision.takeServer,
      );
    });

    test('different status, local newer -> takeLocal', () {
      expect(
        decideAttendanceMerge(
          localStatus: 'absent',
          serverStatus: 'present',
          localUpdatedAt: DateTime.utc(2026, 12, 10, 9),
          serverUpdatedAt: DateTime.utc(2026, 12, 10, 8),
          serverNow: now,
          localNow: now,
        ),
        AttendanceMergeDecision.takeLocal,
      );
    });

    test('different status, tied -> parkForReview (do not guess)', () {
      final t = DateTime.utc(2026, 12, 10, 8);
      expect(
        decideAttendanceMerge(
          localStatus: 'late',
          serverStatus: 'leave',
          localUpdatedAt: t,
          serverUpdatedAt: t,
          serverNow: now,
          localNow: now,
        ),
        AttendanceMergeDecision.parkForReview,
      );
    });

    test('local time unknown -> parkForReview', () {
      expect(
        decideAttendanceMerge(
          localStatus: 'present',
          serverStatus: 'absent',
          localUpdatedAt: null,
          serverUpdatedAt: DateTime.utc(2026, 12, 10, 8),
          serverNow: now,
          localNow: now,
        ),
        AttendanceMergeDecision.parkForReview,
      );
    });

    test('server updated_at unknown -> parkForReview', () {
      expect(
        decideAttendanceMerge(
          localStatus: 'present',
          serverStatus: 'absent',
          localUpdatedAt: DateTime.utc(2026, 12, 10, 8),
          serverUpdatedAt: null,
          serverNow: now,
          localNow: now,
        ),
        AttendanceMergeDecision.parkForReview,
      );
    });

    test('no server_time (pre-084) -> parkForReview', () {
      expect(
        decideAttendanceMerge(
          localStatus: 'present',
          serverStatus: 'absent',
          localUpdatedAt: DateTime.utc(2026, 12, 10, 9),
          serverUpdatedAt: DateTime.utc(2026, 12, 10, 8),
        ),
        AttendanceMergeDecision.parkForReview,
      );
    });
  });

  group('attendance merge — engine branch (REG-P2-055)', () {
    test('same mark on both sides converges with no conflict record', () async {
      final db = _openTestDb();
      final transport = _FakeSyncTransport();
      transport.onApply = (params) async => {
            'ok': false,
            'reason': 'conflict',
            'server_revision': 5,
            'server_row': _serverRow(status: 'present', updatedAt: _t1),
            'financial': false,
            'server_time': DateTime.now().toUtc().toIso8601String(),
          };
      final engine = SyncEngine(
        db: db,
        tenantId: 't1',
        transport: transport,
        isOnlineOverride: () async => true,
      );
      await _enqueueAttendanceMark(db, status: 'present', updatedAt: _t0);

      await engine.pushOnce();

      expect(await _queueStatus(db), 'done');
      expect(await _conflictCount(db), 0);
      expect(await _localStatus(db), 'present');
    });

    test('server-newer different mark applies the server mark locally',
        () async {
      final db = _openTestDb();
      final transport = _FakeSyncTransport();
      transport.onApply = (params) async => {
            'ok': false,
            'reason': 'conflict',
            'server_revision': 5,
            'server_row': _serverRow(status: 'absent', updatedAt: _t1),
            'financial': false,
            'server_time': DateTime.now().toUtc().toIso8601String(),
          };
      final engine = SyncEngine(
        db: db,
        tenantId: 't1',
        transport: transport,
        isOnlineOverride: () async => true,
      );
      // Local device marked present at 08:00; server has absent at 09:00.
      await _enqueueAttendanceMark(db, status: 'present', updatedAt: _t0);

      await engine.pushOnce();

      expect(await _queueStatus(db), 'done');
      expect(await _conflictCount(db), 0);
      expect(await _localStatus(db), 'absent');
    });

    test('local-newer different mark rebases and retries once', () async {
      final db = _openTestDb();
      final transport = _FakeSyncTransport();
      var calls = 0;
      transport.onApply = (params) async {
        calls++;
        if (calls == 1) {
          return {
            'ok': false,
            'reason': 'conflict',
            'server_revision': 5,
            'server_row': _serverRow(status: 'present', updatedAt: _t0),
            'financial': false,
            'server_time': DateTime.now().toUtc().toIso8601String(),
          };
        }
        return {'ok': true, 'new_revision': 6};
      };
      final engine = SyncEngine(
        db: db,
        tenantId: 't1',
        transport: transport,
        isOnlineOverride: () async => true,
      );
      // Local device marked absent at 09:00; server has present at 08:00.
      await _enqueueAttendanceMark(db, status: 'absent', updatedAt: _t1);

      await engine.pushOnce();

      expect(calls, 2);
      expect(await _queueStatus(db), 'done');
      expect(await _conflictCount(db), 0);
      expect(await _localStatus(db), 'absent');
    });

    // Phase 13c duplicate register: another device created the same
    // (student, date, timing) row under a different id; migration 068
    // surfaces conflict_kind=duplicate_attendance with that row.
    Map<String, dynamic> duplicateRow({
      required String status,
      required String updatedAt,
    }) =>
        {
          ..._serverRow(status: status, updatedAt: updatedAt),
          'id': 'att-2',
          'timing_id': 'timing-fajr',
        };

    test('duplicate register, same mark: local duplicate converges away',
        () async {
      final db = _openTestDb();
      final transport = _FakeSyncTransport();
      transport.onApply = (params) async => {
            'ok': false,
            'reason': 'already_exists',
            'conflict_kind': 'duplicate_attendance',
            'server_revision': 5,
            'server_row': duplicateRow(status: 'present', updatedAt: _t1),
            'financial': false,
            'server_time': DateTime.now().toUtc().toIso8601String(),
          };
      final engine = SyncEngine(
        db: db,
        tenantId: 't1',
        transport: transport,
        isOnlineOverride: () async => true,
      );
      await _enqueueAttendanceMark(db, status: 'present', updatedAt: _t0);

      await engine.pushOnce();

      expect(await _queueStatus(db), 'done');
      expect(await _conflictCount(db), 0);
      // Only the server row remains — no doubled student in register.
      expect(await _localIds(db), ['att-2']);
    });

    test('duplicate register, local newer: mark lands on server row id',
        () async {
      final db = _openTestDb();
      final transport = _FakeSyncTransport();
      var calls = 0;
      transport.onApply = (params) async {
        calls++;
        if (calls == 1) {
          return {
            'ok': false,
            'reason': 'already_exists',
            'conflict_kind': 'duplicate_attendance',
            'server_revision': 5,
            'server_row': duplicateRow(status: 'present', updatedAt: _t0),
            'financial': false,
            'server_time': DateTime.now().toUtc().toIso8601String(),
          };
        }
        return {'ok': true, 'new_revision': 6};
      };
      final engine = SyncEngine(
        db: db,
        tenantId: 't1',
        transport: transport,
        isOnlineOverride: () async => true,
      );
      await _enqueueAttendanceMark(db, status: 'absent', updatedAt: _t1);

      await engine.pushOnce();

      expect(calls, 2);
      // The retry updates the SERVER row, not the local duplicate id,
      // with a fresh operation id (idempotent-wrapper replay guard).
      final retry = transport.applyCalls[1];
      expect(retry['p_entity_id'], 'att-2');
      expect(retry['p_op'], 'update');
      expect('${retry['p_operation_id']}', contains(':dup-merge'));
      expect(await _queueStatus(db), 'done');
      expect(await _conflictCount(db), 0);
      expect(await _localIds(db), ['att-2']);
      final rows = await db.customSelect(
        'SELECT status, timing_id FROM attendance_records WHERE id = ?',
        variables: [Variable.withString('att-2')],
      ).get();
      expect(rows.single.data['status'], 'absent');
      expect(rows.single.data['timing_id'], 'timing-fajr');
    });

    test('retry still conflicting parks for review (REG-P1-003 surfacing)',
        () async {
      final db = _openTestDb();
      final transport = _FakeSyncTransport();
      transport.onApply = (params) async => {
            'ok': false,
            'reason': 'conflict',
            'server_revision': 5,
            'server_row': _serverRow(status: 'present', updatedAt: _t0),
            'financial': false,
            'server_time': DateTime.now().toUtc().toIso8601String(),
          };
      transport.onFetchRow = (table, tenantId, id) async =>
          ServerRowFound(_serverRow(status: 'present', updatedAt: _t0));
      final engine = SyncEngine(
        db: db,
        tenantId: 't1',
        transport: transport,
        isOnlineOverride: () async => true,
      );
      await _enqueueAttendanceMark(db, status: 'absent', updatedAt: _t1);

      await engine.pushOnce();

      expect(await _queueStatus(db), 'dead_letter');
      expect(await _conflictCount(db), 1);
      final rows = await db.customSelect(
        'SELECT local_payload_json FROM sync_conflicts WHERE entity = '
        "'attendance' LIMIT 1",
        variables: const [],
      ).get();
      final payload =
          jsonDecode(rows.first.data['local_payload_json'] as String)
              as Map<String, dynamic>;
      expect(payload['_reason'], 'conflict_after_rebase');
      expect(payload['status'], 'absent');
    });
  });
}
