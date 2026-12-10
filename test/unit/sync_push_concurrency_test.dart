/// Sync push batching tests (REG-P3-062).
///
/// Implementation file under test:
///   lib/core/sync/sync_push.dart
///     (SyncEnginePush.pushOnce / _pushRowsBatched)
///
/// What is real here, against a REAL in-memory Drift database with an
/// injected scriptable transport (same seam as
/// test/unit/sync/rpc_missing_gate_test.dart):
///   * one entity's claimed batch pushes with bounded concurrency —
///     a slow transport shows overlapping in-flight RPCs (max 4), and
///     a 25-row batch finishes far faster than the sequential sum;
///   * ops for the SAME entityId stay strictly ordered (create before
///     update), so a record's op sequence can never overtake itself;
///   * each op still carries its own operation_id (idempotency
///     preserved — the 050/054 dedupe paths are untouched);
///   * the auth gate still pauses the queue mid-batch without burning
///     retries.
///
/// The production transport's live `.rpc()` call is NOT exercised here.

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

Future<Map<String, dynamic>?> _queueRow(
    adb.AppDatabase db, String entityId) async {
  final rows = await db.customSelect(
    'SELECT * FROM sync_queue WHERE entity_id = ? LIMIT 1',
    variables: [Variable.withString(entityId)],
  ).get();
  if (rows.isEmpty) return null;
  return Map<String, dynamic>.from(rows.first.data);
}

/// Scriptable transport that tracks in-flight RPCs: every applyOp
/// waits [delayPerCall] before answering, so overlap is measurable.
class _DelayedTransport implements SyncTransport {
  _DelayedTransport({this.delayPerCall = const Duration(milliseconds: 50)});

  final Duration delayPerCall;
  final List<Map<String, Object?>> applyCalls = [];
  int inFlight = 0;
  int maxInFlight = 0;

  Future<Map<String, dynamic>?> Function(Map<String, Object?> params)? onApply;

  @override
  Future<Map<String, dynamic>?> applyOp(Map<String, Object?> params) async {
    applyCalls.add(params);
    inFlight++;
    if (inFlight > maxInFlight) maxInFlight = inFlight;
    try {
      await Future<void>.delayed(delayPerCall);
      if (onApply != null) {
        final result = await onApply!(params);
        return result;
      }
      return {'ok': true, 'new_revision': 1};
    } finally {
      inFlight--;
    }
  }

  @override
  Future<ServerRowFetch> fetchRow(
      String table, String tenantId, String id) async {
    return const ServerRowAbsent();
  }

  @override
  Future<List<Map<String, dynamic>>> fetchLivePage({
    required String table,
    required String tenantId,
    required int afterVersion,
    required int limit,
  }) async {
    return [];
  }

  @override
  Future<List<Map<String, dynamic>>> fetchTombstonePage({
    required String table,
    required String tenantId,
    required int afterVersion,
    required int limit,
  }) async {
    return [];
  }
}

Future<void> _enqueueStudent(adb.AppDatabase db, String id,
    {String operation = 'create'}) async {
  await db.transaction(() async {
    if (operation == 'create') {
      await SyncEngine.writeLocalRow(
        db,
        table: 'students',
        id: id,
        tenantId: 't1',
        indexed: {'name': 'Student $id'},
        data: {'name': 'Student $id'},
      );
    }
    await SyncQueue.enqueue(
      db,
      tenantId: 't1',
      entity: 'students',
      entityId: id,
      operation: operation,
      payload: {'name': 'Student $id', 'tenant_id': 't1'},
      baseRevision: 0,
    );
  });
}

void main() {
  group('pushOnce batching (REG-P3-062)', () {
    test('a batch overlaps RPCs: max in-flight is the pool size, all drain',
        () async {
      final db = _openTestDb();
      final transport = _DelayedTransport();
      final engine = SyncEngine(
        db: db,
        tenantId: 't1',
        transport: transport,
        isOnlineOverride: () async => true,
      );
      for (var i = 0; i < 8; i++) {
        await _enqueueStudent(db, 's$i');
      }

      final stopwatch = Stopwatch()..start();
      await engine.pushOnce();
      stopwatch.stop();

      expect(transport.applyCalls, hasLength(8));
      // Bounded concurrency: the pool overlaps calls (sequential would
      // never exceed 1 in flight) but never exceeds the pool size.
      expect(transport.maxInFlight, greaterThan(1));
      expect(transport.maxInFlight, lessThanOrEqualTo(4));
      // 8 rows × 50ms sequential would be ~400ms; the pool finishes in
      // ~2 rounds (~100ms). Generous ceiling — this pins the batching,
      // not the machine.
      expect(stopwatch.elapsedMilliseconds, lessThan(350));
      for (var i = 0; i < 8; i++) {
        final q = await _queueRow(db, 's$i');
        expect(q!['sync_status'], 'done');
      }
    });

    test('same-entityId ops stay ordered: create before update', () async {
      final db = _openTestDb();
      final transport = _DelayedTransport();
      final engine = SyncEngine(
        db: db,
        tenantId: 't1',
        transport: transport,
        isOnlineOverride: () async => true,
      );
      await _enqueueStudent(db, 's1', operation: 'create');
      await _enqueueStudent(db, 's1', operation: 'update');
      await _enqueueStudent(db, 's2', operation: 'create');

      await engine.pushOnce();

      expect(transport.applyCalls, hasLength(3));
      final s1Ops = [
        for (final c in transport.applyCalls)
          if (c['p_entity_id'] == 's1') c['p_op'],
      ];
      // The record's own sequence never overtakes itself, even though
      // s2's op may run concurrently with s1's.
      expect(s1Ops, ['insert', 'update']);
    });

    test('each op keeps its own operation_id (idempotency preserved)',
        () async {
      final db = _openTestDb();
      final transport = _DelayedTransport();
      final engine = SyncEngine(
        db: db,
        tenantId: 't1',
        transport: transport,
        isOnlineOverride: () async => true,
      );
      for (var i = 0; i < 6; i++) {
        await _enqueueStudent(db, 's$i');
      }

      await engine.pushOnce();

      final ids = transport.applyCalls
          .map((c) => c['p_operation_id'] as String)
          .toList();
      expect(ids.toSet().length, ids.length,
          reason: 'no two ops may share an operation_id');
    });

    test('auth failure mid-batch pauses the queue, rows stay pending',
        () async {
      final db = _openTestDb();
      var calls = 0;
      final transport = _DelayedTransport(delayPerCall: Duration.zero)
        ..onApply = (_) async {
          calls++;
          if (calls == 1) throw const SyncAuthException();
          return {'ok': true, 'new_revision': 1};
        };
      final engine = SyncEngine(
        db: db,
        tenantId: 't1',
        transport: transport,
        isOnlineOverride: () async => true,
      );
      for (var i = 0; i < 4; i++) {
        await _enqueueStudent(db, 's$i');
      }

      await engine.pushOnce();

      expect(engine.authPaused, isTrue);
      // The auth-failed row was released back to pending untouched —
      // no retry burned, no dead letter — exactly as the sequential
      // path behaved (d6).
      var pending = 0;
      var done = 0;
      for (var i = 0; i < 4; i++) {
        final q = await _queueRow(db, 's$i');
        if (q!['sync_status'] == 'pending') pending++;
        if (q['sync_status'] == 'done') done++;
        expect((q['retry_count'] as num).toInt(), 0);
      }
      expect(pending, greaterThan(0));
      expect(pending + done, 4);
    });
  });
}
