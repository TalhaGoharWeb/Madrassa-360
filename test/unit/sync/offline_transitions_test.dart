// Offline/online transition tests for the Phase-5 sync engine.
//
// Implementation files under test:
//   lib/core/sync/sync_engine.dart  (decideNormalConflict, isFinancialConflict,
//                                    SyncConflict, SyncQueue, SyncEngine.writeLocalRow,
//                                    SyncEngine.softDeleteLocalRow, financialEntities)
//   lib/data/local/app_database.dart (sync_queue / envelope tables, in-memory)
//
// What is real here:
//   * decideNormalConflict — the EXACT pure function the engine calls inside
//     _handleConflict for normal-entity conflicts (annotated @visibleForTesting
//     for this purpose). Every branch is pinned.
//   * isFinancialConflict — the exact predicate (server `financial` flag
//     authoritative, client financialEntities set as fallback).
//   * SyncConflict.cleanLocalPayload — the exact stripping logic used before
//     any conflict retry payload is built; fromRow/getters as the review UI
//     consumes them.
//   * SyncQueue.enqueue + SyncEngine.writeLocalRow / softDeleteLocalRow —
//     executed against a REAL in-memory Drift database: enqueue atomicity,
//     FIFO ordering contract, tombstone fields, and the sync_queue CHECK
//     constraint on `operation`.
//   * financialEntities — the client fallback set the engine consults when
//     the server omits its `financial` flag.
//
// HONESTY NOTE: the full push/pull cycle (queue drain on reconnect, no
// duplicate push after restart, 401-vs-transport retry accounting, the
// resolveConflictKeepServer op-scoping from the offline-first audit §13,
// and tombstone-pull exactness) now runs against a REAL in-memory Drift
// database with an injected FakeSyncTransport. SyncEngine accepts an
// optional SyncTransport + isOnlineOverride in its constructor; production
// uses SupabaseSyncTransport. The transport seam covers the RPC, single-row
// fetch, and pull pages; storage uploads (pending_uploads) still use the
// live client and are not covered here.

import 'dart:convert';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/sync/sync_engine.dart';
// Aliased: defines a Drift `Table` named `SyncQueue` which conflicts with the
// engine's `SyncQueue` enqueue helper. The table itself is unused here.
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

Future<List<String>> _queueOrder(adb.AppDatabase db) async {
  final rows = await db
      .customSelect(
        'SELECT entity_id FROM sync_queue ORDER BY created_at, operation_id',
      )
      .get();
  return rows.map((r) => '${r.data['entity_id']}').toList();
}

Future<String?> _queueStatus(adb.AppDatabase db, String operationId) async {
  final rows = await db.customSelect(
    'SELECT sync_status FROM sync_queue WHERE operation_id = ? LIMIT 1',
    variables: [Variable.withString(operationId)],
  ).get();
  if (rows.isEmpty) return null;
  return '${rows.first.data['sync_status']}';
}

Future<void> _insertQueueRow(
  adb.AppDatabase db, {
  required String operationId,
  required String entity,
  required String entityId,
  required String status,
}) async {
  await db.customInsert(
    'INSERT INTO sync_queue (operation_id, tenant_id, entity, entity_id, '
    'operation, payload_json, base_revision, created_at, sync_status, '
    'retry_count, last_error, next_retry_at) '
    "VALUES (?, 't1', ?, ?, 'update', '{}', 1, 1000, ?, 0, NULL, NULL)",
    variables: [
      Variable.withString(operationId),
      Variable.withString(entity),
      Variable.withString(entityId),
      Variable.withString(status),
    ],
  );
}

Future<int> _insertConflictRow(
  adb.AppDatabase db, {
  required String entity,
  required String entityId,
  required String operationId,
}) async {
  final local = jsonEncode({
    'name': 'Local',
    '_op': 'update',
    '_reason': 'conflict',
    '_financial': false,
    '_operation_id': operationId,
  });
  return await db.customInsert(
    'INSERT INTO sync_conflicts (tenant_id, entity, entity_id, '
    'local_payload_json, server_payload_json, server_revision, '
    'created_at, resolved) VALUES '
    "('t1', ?, ?, ?, '', 5, 1000, 0)",
    variables: [
      Variable.withString(entity),
      Variable.withString(entityId),
      Variable.withString(local),
    ],
  );
}

/// Scriptable fake for [SyncTransport]. Records every call; handlers can
/// be swapped per test to simulate success, conflicts, auth failures,
/// and pull pages.
class _FakeSyncTransport implements SyncTransport {
  final List<Map<String, Object?>> applyCalls = [];

  Future<Map<String, dynamic>?> Function(Map<String, Object?> params)? onApply;
  Future<ServerRowFetch> Function(String table, String tenantId, String id)?
      onFetchRow;
  Future<List<Map<String, dynamic>>> Function(int afterVersion)?
      onFetchLivePage;
  Future<List<Map<String, dynamic>>> Function(int afterVersion)?
      onFetchTombstonePage;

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
  }) async {
    if (onFetchLivePage != null) return onFetchLivePage!(afterVersion);
    return [];
  }

  @override
  Future<List<Map<String, dynamic>>> fetchTombstonePage({
    required String table,
    required String tenantId,
    required int afterVersion,
    required int limit,
  }) async {
    if (onFetchTombstonePage != null) {
      return onFetchTombstonePage!(afterVersion);
    }
    return [];
  }
}

void main() {
  group('decideNormalConflict — pure conflict rule (Wave C)', () {
    final now = DateTime.utc(2026, 10, 3, 13);
    test('server newer -> takeServer (park)', () {
      expect(
        decideNormalConflict(
          serverUpdatedAt: DateTime.utc(2026, 10, 3, 12, 0, 1),
          localUpdatedAt: DateTime.utc(2026, 10, 3, 12, 0, 0),
          serverNow: now,
          localNow: now,
        ),
        NormalConflictDecision.takeServer,
      );
    });

    test('local provably newer on server clock -> rebaseAndRetry', () {
      expect(
        decideNormalConflict(
          serverUpdatedAt: DateTime.utc(2026, 10, 3, 12, 0, 0),
          localUpdatedAt: DateTime.utc(2026, 10, 3, 12, 0, 1),
          serverNow: now,
          localNow: now,
        ),
        NormalConflictDecision.rebaseAndRetry,
      );
    });

    test('tied timestamps -> takeServer (park, do not guess)', () {
      final t = DateTime.utc(2026, 10, 3, 12, 0, 0);
      expect(
        decideNormalConflict(
            serverUpdatedAt: t,
            localUpdatedAt: t,
            serverNow: now,
            localNow: now),
        NormalConflictDecision.takeServer,
      );
    });

    test('local time unknown -> takeServer', () {
      expect(
        decideNormalConflict(
          serverUpdatedAt: DateTime.utc(2026, 10, 3, 12, 0, 0),
          localUpdatedAt: null,
          serverNow: now,
          localNow: now,
        ),
        NormalConflictDecision.takeServer,
      );
    });

    test('server updated_at unknown -> takeServer (park)', () {
      expect(
        decideNormalConflict(
          serverUpdatedAt: null,
          localUpdatedAt: DateTime.utc(2026, 10, 3, 12, 0, 0),
          serverNow: now,
          localNow: now,
        ),
        NormalConflictDecision.takeServer,
      );
    });

    test('no server_time (pre-084) -> park even if local looks newer', () {
      expect(
        decideNormalConflict(
          serverUpdatedAt: DateTime.utc(2026, 10, 3, 12, 0, 0),
          localUpdatedAt: DateTime.utc(2026, 10, 3, 12, 0, 1),
        ),
        NormalConflictDecision.takeServer,
      );
    });
  });

  group('isFinancialConflict — server flag authoritative', () {
    test('server flag true wins even for non-financial entity', () {
      expect(
        isFinancialConflict(serverFinancialFlag: true, entity: 'students'),
        isTrue,
      );
    });

    test('client fallback set catches financial entity without flag', () {
      expect(
        isFinancialConflict(serverFinancialFlag: false, entity: 'payments'),
        isTrue,
      );
      expect(
        isFinancialConflict(serverFinancialFlag: false, entity: 'invoices'),
        isTrue,
      );
    });

    test('normal entity without flag is not financial', () {
      expect(
        isFinancialConflict(serverFinancialFlag: false, entity: 'students'),
        isFalse,
      );
      expect(
        isFinancialConflict(serverFinancialFlag: false, entity: 'attendance'),
        isFalse,
      );
    });

    test('financialEntities covers every money-moving entity', () {
      for (final e in [
        'invoices',
        'payments',
        'transactions',
        'refunds',
        'accounts',
        'income',
        'expenses',
        'discounts',
        'scholarships',
        'invoice_items',
        'fees',
      ]) {
        expect(financialEntities.contains(e), isTrue, reason: e);
      }
    });
  });

  group('SyncConflict model — review metadata handling', () {
    test('cleanLocalPayload strips underscore review keys', () {
      const c = SyncConflict(
        id: 1,
        tenantId: 't1',
        entity: 'payments',
        entityId: 'p1',
        localPayload: {
          'amount': 500,
          '_op': 'update',
          '_reason': 'conflict',
          '_financial': true,
        },
        serverRevision: 7,
        resolved: false,
        createdAtMs: 0,
      );
      expect(c.cleanLocalPayload, {'amount': 500});
      expect(c.isFinancial, isTrue);
      expect(c.operation, 'update');
      expect(c.reason, 'conflict');
      expect(c.status, 'unresolved');
    });

    test('fromRow tolerates missing/invalid JSON', () {
      final c = SyncConflict.fromRow({
        'id': 3,
        'tenant_id': 't1',
        'entity': 'students',
        'entity_id': 's1',
        'local_payload_json': 'not-json{{{',
        'server_payload_json': '',
        'server_revision': null,
        'resolved': 0,
        'created_at': 0,
      });
      expect(c.localPayload, isEmpty);
      expect(c.serverPayload, isNull);
      expect(c.operation, 'update'); // default when _op absent
    });
  });

  group('sync_queue + envelope writes (in-memory Drift)', () {
    test('enqueue inside the write transaction is atomic and pending',
        () async {
      final db = _openTestDb();
      await db.transaction(() async {
        await SyncEngine.writeLocalRow(
          db,
          table: 'students',
          id: 's1',
          tenantId: 't1',
          indexed: {'name': 'Test Student'},
          data: {'name': 'Test Student', 'roll_no': '1'},
        );
        await SyncQueue.enqueue(
          db,
          tenantId: 't1',
          entity: 'students',
          entityId: 's1',
          operation: 'create',
          payload: {'name': 'Test Student'},
          baseRevision: 0,
        );
      });

      final local = await LocalRows.byId(db, 'students', 't1', 's1');
      expect(local, isNotNull);
      expect(local!['revision'], 1);
      expect(local['server_revision'], isNull);

      final q = await _queueRow(db, 's1');
      expect(q, isNotNull);
      expect(q!['sync_status'], 'pending');
      expect(q['retry_count'], 0);
      expect(q['operation'], 'create');
    });

    test('queue CHECK constraint rejects unknown operations', () async {
      final db = _openTestDb();
      expect(
        () => SyncQueue.enqueue(
          db,
          tenantId: 't1',
          entity: 'students',
          entityId: 's9',
          operation: 'bogus',
          payload: const {},
          baseRevision: 0,
        ),
        throwsA(anything),
      );
    });

    test('FIFO order follows created_at', () async {
      final db = _openTestDb();
      for (final id in ['a', 'b', 'c']) {
        await SyncQueue.enqueue(
          db,
          tenantId: 't1',
          entity: 'students',
          entityId: id,
          operation: 'create',
          payload: const {},
          baseRevision: 0,
        );
      }
      // Pin deterministic timestamps so the ordering contract is exact:
      // the engine's claim query is ORDER BY created_at.
      var t = 1000;
      for (final id in ['a', 'b', 'c']) {
        await db.customUpdate(
          'UPDATE sync_queue SET created_at = ? WHERE entity_id = ?',
          variables: [Variable.withInt(t), Variable.withString(id)],
        );
        t += 10;
      }
      expect(await _queueOrder(db), ['a', 'b', 'c']);
    });

    test('softDeleteLocalRow sets tombstone fields and bumps revision',
        () async {
      final db = _openTestDb();
      await SyncEngine.writeLocalRow(
        db,
        table: 'students',
        id: 's2',
        tenantId: 't1',
        indexed: const {'name': 'Gone Student'},
        data: const {'name': 'Gone Student'},
      );
      await SyncEngine.softDeleteLocalRow(
        db,
        table: 'students',
        id: 's2',
        tenantId: 't1',
      );
      final local = await LocalRows.byId(db, 'students', 't1', 's2');
      // byId filters deleted_at IS NULL -> tombstoned row is invisible.
      expect(local, isNull);
      final raw = await db.customSelect(
        'SELECT deleted_at, revision FROM students WHERE id = ?',
        variables: [Variable.withString('s2')],
      ).get();
      expect(raw, isNotEmpty);
      expect((raw.first.data['deleted_at'] as num?)?.toInt(), greaterThan(0));
      expect((raw.first.data['revision'] as num).toInt(), 2);
    });
  });

  group('offline transitions with injected transport', () {
    // ── Fake transport ──────────────────────────────────────
    // Implements SyncTransport with scriptable responses; records every
    // call so tests can assert wire behavior (operation_id sent, no
    // duplicate pushes, auth failures distinct from transport failures).

    test('queue drains on reconnect after offline writes', () async {
      final db = _openTestDb();
      final transport = _FakeSyncTransport();
      final engine = SyncEngine(
        db: db,
        tenantId: 't1',
        transport: transport,
        isOnlineOverride: () async => true,
      );

      // Two offline writes (as repositories do: local row + enqueue).
      for (final id in ['s1', 's2']) {
        await db.transaction(() async {
          await SyncEngine.writeLocalRow(
            db,
            table: 'students',
            id: id,
            tenantId: 't1',
            indexed: {'name': 'Student $id'},
            data: {'name': 'Student $id'},
          );
          await SyncQueue.enqueue(
            db,
            tenantId: 't1',
            entity: 'students',
            entityId: id,
            operation: 'create',
            payload: {'name': 'Student $id', 'tenant_id': 't1'},
            baseRevision: 0,
          );
        });
      }

      await engine.pushOnce();

      // Both ops applied exactly once, queue drained.
      expect(transport.applyCalls.length, 2);
      final pending = await db.customSelect(
        "SELECT COUNT(*) AS n FROM sync_queue WHERE sync_status != 'done'",
        variables: const [],
      ).get();
      expect((pending.first.data['n'] as num).toInt(), 0);

      // d5: the wire carries the queue's operation_id for dedupe.
      for (final call in transport.applyCalls) {
        expect(call['p_operation_id'], isNotNull);
        expect((call['p_operation_id'] as String).isNotEmpty, isTrue);
      }
      // The two ops have distinct operation_ids.
      final opIds = transport.applyCalls
          .map((c) => c['p_operation_id'] as String)
          .toSet();
      expect(opIds.length, 2);
    });

    test('no duplicate push of the same operation_id after restart', () async {
      final db = _openTestDb();
      final transport = _FakeSyncTransport();
      // First attempt: transport fails AFTER the server applied
      // (simulated by returning null on the first call for s1).
      var s1Calls = 0;
      transport.onApply = (params) async {
        if (params['p_entity_id'] == 's1') {
          s1Calls++;
          if (s1Calls == 1) return null; // timeout after server applied
        }
        return {'ok': true, 'new_revision': 1};
      };
      final engine = SyncEngine(
        db: db,
        tenantId: 't1',
        transport: transport,
        isOnlineOverride: () async => true,
      );

      await db.transaction(() async {
        await SyncEngine.writeLocalRow(
          db,
          table: 'students',
          id: 's1',
          tenantId: 't1',
          indexed: const {'name': 'Dup Test'},
          data: const {'name': 'Dup Test'},
        );
        await SyncQueue.enqueue(
          db,
          tenantId: 't1',
          entity: 'students',
          entityId: 's1',
          operation: 'create',
          payload: const {'name': 'Dup Test', 'tenant_id': 't1'},
          baseRevision: 0,
        );
      });

      // First push: transport "times out" → row stays queued (failed).
      await engine.pushOnce();
      var q = await _queueRow(db, 's1');
      expect(q!['sync_status'], 'failed');

      // Simulate the server having applied it despite the timeout, then
      // reporting already_applied on retry (migration 050 behavior).
      transport.onApply = (params) async => {
            'ok': true,
            'new_revision': 1,
            'already_applied': true,
          };
      // Simulate time passing: clear the backoff so the row is due.
      await db.customUpdate(
        "UPDATE sync_queue SET next_retry_at = NULL WHERE entity_id = 's1'",
        variables: const [],
      );

      // "Restart": new engine instance, same DB.
      final engine2 = SyncEngine(
        db: db,
        tenantId: 't1',
        transport: transport,
        isOnlineOverride: () async => true,
      );
      await engine2.pushOnce();

      q = await _queueRow(db, 's1');
      expect(q!['sync_status'], 'done');
      // The op was sent twice (timeout + retry) but the server deduped —
      // the client sent the SAME operation_id both times.
      final opIds = transport.applyCalls
          .map((c) => c['p_operation_id'] as String)
          .toSet();
      expect(opIds.length, 1,
          reason: 'retry must reuse the operation_id for server dedupe');
    });

    test('401 does not burn transport retries; prompts re-login instead',
        () async {
      final db = _openTestDb();
      final transport = _FakeSyncTransport();
      transport.onApply = (_) async => throw const SyncAuthException();
      final engine = SyncEngine(
        db: db,
        tenantId: 't1',
        transport: transport,
        isOnlineOverride: () async => true,
      );

      await SyncQueue.enqueue(
        db,
        tenantId: 't1',
        entity: 'students',
        entityId: 's9',
        operation: 'create',
        payload: const {'name': 'Auth Test', 'tenant_id': 't1'},
        baseRevision: 0,
      );

      // Push 6 times (more than _maxRetries) — none should burn a retry.
      for (var i = 0; i < 6; i++) {
        await engine.pushOnce();
      }

      final q = await _queueRow(db, 's9');
      // d6: still pending (never failed, never dead-lettered), retries 0.
      expect(q!['sync_status'], 'pending');
      expect(q['retry_count'], 0);
      expect(engine.authPaused, isTrue);
    });

    test('resolveConflictKeepServer completes only the conflicted operation_id',
        () async {
      final db = _openTestDb();
      final transport = _FakeSyncTransport();
      // Server row fetch returns a row (keep-server applies it).
      transport.onFetchRow = (_, __, ___) async => const ServerRowFound({
            'id': 's1',
            'tenant_id': 't1',
            'revision': 5,
            'updated_at': '2026-10-15T10:00:00Z',
            'name': 'Server Name',
          });
      final engine = SyncEngine(
        db: db,
        tenantId: 't1',
        transport: transport,
        isOnlineOverride: () async => true,
      );

      // Conflict for s1 (parked op_1), plus a NEWER user op for s1 (op_2)
      // queued after the conflict — d3: keep-server must NOT touch op_2.
      await db.customSelect('SELECT 1', variables: const []).get(); // warm
      await _insertQueueRow(db,
          operationId: 'op_1',
          entity: 'students',
          entityId: 's1',
          status: 'dead_letter');
      await _insertQueueRow(db,
          operationId: 'op_2',
          entity: 'students',
          entityId: 's1',
          status: 'pending');
      final conflictId = await _insertConflictRow(db,
          entity: 'students', entityId: 's1', operationId: 'op_1');

      await engine.resolveConflictKeepServer(conflictId);

      final op1 = await _queueStatus(db, 'op_1');
      final op2 = await _queueStatus(db, 'op_2');
      expect(op1, 'done', reason: 'the conflicted op is completed');
      expect(op2, 'pending',
          reason: 'd3: newer user work must NOT be marked done');
    });

    test('tombstone pulled from server deletes local row exactly once',
        () async {
      final db = _openTestDb();
      final transport = _FakeSyncTransport();
      // Live page empty; tombstone page has s1 at version 10.
      transport.onFetchLivePage = (_) async => [];
      transport.onFetchTombstonePage = (_) async => [
            {'id': 's1', 'server_version': 10},
          ];
      final engine = SyncEngine(
        db: db,
        tenantId: 't1',
        transport: transport,
        isOnlineOverride: () async => true,
      );

      // Local live row for s1.
      await SyncEngine.writeLocalRow(
        db,
        table: 'students',
        id: 's1',
        tenantId: 't1',
        indexed: const {'name': 'To Delete'},
        data: const {'name': 'To Delete'},
      );

      await engine.pullOnce();

      // Row deleted locally…
      final local = await LocalRows.byId(db, 'students', 't1', 's1');
      expect(local, isNull);
      // Wave F (N1): split watermarks — the tombstone pass advances
      // only 'students#tomb'; the live watermark must NOT jump over
      // un-pulled live rows.
      Future<int> wmOf(String entity) async {
        final rows = await db.customSelect(
          'SELECT last_server_version AS v FROM sync_state '
          'WHERE entity = ? AND tenant_id = ?',
          variables: [
            Variable.withString(entity),
            Variable.withString('t1'),
          ],
        ).get();
        return rows.isEmpty ? 0 : (rows.first.data['v'] as num).toInt();
      }

      expect(await wmOf('students'), 0,
          reason: 'live watermark untouched by tombstone pass');
      expect(await wmOf('students#tomb'), 10);

      // Second pull: tombstone page now empty (already consumed) → the
      // delete is not re-applied and the watermark is stable.
      transport.onFetchTombstonePage = (_) async => [];
      await engine.pullOnce();
      expect(await wmOf('students'), 0);
      expect(await wmOf('students#tomb'), 10);
    });
  });

  group('d1/d2 regression — conflict handling never destroys silently', () {
    test('server_newer conflict parks for review instead of overwriting',
        () async {
      final db = _openTestDb();
      final transport = _FakeSyncTransport();
      // RPC reports conflict; server row is NEWER than the local edit.
      transport.onApply = (_) async => {
            'ok': false,
            'reason': 'conflict',
            'server_revision': 8,
            'server_row': {
              'id': 's1',
              'tenant_id': 't1',
              'revision': 8,
              'updated_at': '2026-10-15T12:00:00Z', // newer
              'name': 'Server Edit',
            },
            'financial': false,
          };
      final engine = SyncEngine(
        db: db,
        tenantId: 't1',
        transport: transport,
        isOnlineOverride: () async => true,
      );

      // Local edit (older timestamp).
      await db.transaction(() async {
        await SyncEngine.writeLocalRow(
          db,
          table: 'students',
          id: 's1',
          tenantId: 't1',
          indexed: const {'name': 'My Local Edit'},
          data: const {
            'name': 'My Local Edit',
            'updated_at': '2026-10-15T11:00:00Z'
          },
        );
        await SyncQueue.enqueue(
          db,
          tenantId: 't1',
          entity: 'students',
          entityId: 's1',
          operation: 'update',
          payload: const {
            'name': 'My Local Edit',
            'tenant_id': 't1',
            'updated_at': '2026-10-15T11:00:00Z',
          },
          baseRevision: 7,
        );
      });

      await engine.pushOnce();

      // d1: local row NOT overwritten…
      final local = await LocalRows.byId(db, 'students', 't1', 's1');
      final data = local!['_data'] as Map<String, dynamic>;
      expect(data['name'], 'My Local Edit');
      // …conflict parked for review…
      final conflicts = await db.customSelect(
        'SELECT * FROM sync_conflicts WHERE entity_id = ? AND resolved = 0',
        variables: [Variable.withString('s1')],
      ).get();
      expect(conflicts.length, 1);
      final lp = Map<String, dynamic>.from(
          jsonDecode(conflicts.first.data['local_payload_json'] as String)
              as Map);
      expect(lp['_reason'], 'server_newer_or_time_untrusted');
      // …queue parked as dead_letter (held, not done, not deleted).
      final q = await _queueRow(db, 's1');
      expect(q!['sync_status'], 'dead_letter');
    });

    test('failed conflict-row fetch retries instead of deleting local',
        () async {
      final db = _openTestDb();
      final transport = _FakeSyncTransport();
      // RPC reports conflict WITHOUT server_row; the fallback fetch FAILS.
      transport.onApply = (_) async => {
            'ok': false,
            'reason': 'conflict',
            'server_revision': 8,
            'financial': false,
            // no server_row → engine falls back to _fetchServerRow
          };
      transport.onFetchRow = (_, __, ___) async => const ServerRowFetchFailed();
      final engine = SyncEngine(
        db: db,
        tenantId: 't1',
        transport: transport,
        isOnlineOverride: () async => true,
      );

      await db.transaction(() async {
        await SyncEngine.writeLocalRow(
          db,
          table: 'students',
          id: 's1',
          tenantId: 't1',
          indexed: const {'name': 'Keep Me'},
          data: const {'name': 'Keep Me'},
        );
        await SyncQueue.enqueue(
          db,
          tenantId: 't1',
          entity: 'students',
          entityId: 's1',
          operation: 'update',
          payload: const {'name': 'Keep Me', 'tenant_id': 't1'},
          baseRevision: 7,
        );
      });

      await engine.pushOnce();

      // d2: local row SURVIVES a failed fetch; op is retried, not converged.
      final local = await LocalRows.byId(db, 'students', 't1', 's1');
      expect(local, isNotNull);
      final q = await _queueRow(db, 's1');
      expect(q!['sync_status'], 'failed',
          reason: 'transient fetch failure → backoff, never delete');
      final conflicts = await db.customSelect(
        'SELECT COUNT(*) AS n FROM sync_conflicts WHERE entity_id = ?',
        variables: [Variable.withString('s1')],
      ).get();
      expect((conflicts.first.data['n'] as num).toInt(), 0);
    });

    test('confirmed-absent server row still converges as deleted', () async {
      final db = _openTestDb();
      final transport = _FakeSyncTransport();
      transport.onApply = (_) async => {
            'ok': false,
            'reason': 'conflict',
            'server_revision': 0,
            'financial': false,
          };
      transport.onFetchRow = (_, __, ___) async => const ServerRowAbsent();
      final engine = SyncEngine(
        db: db,
        tenantId: 't1',
        transport: transport,
        isOnlineOverride: () async => true,
      );

      await db.transaction(() async {
        await SyncEngine.writeLocalRow(
          db,
          table: 'students',
          id: 's1',
          tenantId: 't1',
          indexed: const {'name': 'Gone'},
          data: const {'name': 'Gone'},
        );
        await SyncQueue.enqueue(
          db,
          tenantId: 't1',
          entity: 'students',
          entityId: 's1',
          operation: 'update',
          payload: const {'name': 'Gone', 'tenant_id': 't1'},
          baseRevision: 7,
        );
      });

      await engine.pushOnce();

      // Confirmed absent → converge: local row dropped, op done.
      final local = await LocalRows.byId(db, 'students', 't1', 's1');
      expect(local, isNull);
      final q = await _queueRow(db, 's1');
      expect(q!['sync_status'], 'done');
    });
  });
}
