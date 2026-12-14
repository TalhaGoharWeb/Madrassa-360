// Wave A sync-engine regressions (deep audit 2026-12-13, Area 5):
//
//   SYNC-C2 chained offline ops carried a stale base_revision — the
//           second op (payment draft -> post) always conflicted
//           server-side and financial ops parked forever.
//   SYNC-H1 dead-letter retry replayed the stored failure forever
//           (same operation_id; sync_apply_idempotent returns the
//           stored result verbatim, 050/054).
//   SYNC-H2 conflict review "keep server" deleted the local row when
//           the server fetch transiently failed.
//   SYNC-C4 manual ledger entries (transactions) never synced —
//           permission map fail-closed since 034; restored by
//           migration 081 (asserted here + chained draft -> post).
//
// Unlike the older fakes (which returned ok for everything), the fake
// server below enforces the real server semantics that caused these
// bugs: revision-predicated update/delete (mismatch = conflict with
// the financial flag), already_exists on duplicate insert, and
// operation_id result storage + verbatim replay (050/054).

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/sync/sync_engine.dart';
import 'package:madrasa_360/data/local/app_database.dart' as adb;

const _tenant = 't1';
const _financial = {'payments', 'transactions', 'income', 'expenses'};

/// In-memory stand-in for sync_apply + sync_apply_idempotent.
class _FakeServer implements SyncTransport {
  /// '$entity/$id' -> server row (includes revision + deleted_at).
  final Map<String, Map<String, dynamic>> rows = {};

  /// operation_id -> stored result, replayed verbatim (050/054).
  final Map<String, Map<String, dynamic>> storedResults = {};

  /// operation_ids whose next call fails at transport level (null,
  /// nothing stored) — a timeout, not a server decision.
  final Set<String> failOnceOpIds = {};

  final List<Map<String, Object?>> applyCalls = [];
  bool failFetch = false;

  void seed(String entity, String id, int revision, Map<String, dynamic> row) {
    rows['$entity/$id'] = {
      'id': id,
      'tenant_id': _tenant,
      'revision': revision,
      'deleted_at': null,
      ...row,
    };
  }

  Map<String, dynamic>? row(String entity, String id) => rows['$entity/$id'];

  @override
  Future<Map<String, dynamic>?> applyOp(Map<String, Object?> params) async {
    applyCalls.add(params);
    final opId = '${params['p_operation_id']}';
    if (failOnceOpIds.remove(opId)) return null; // transport failure
    final stored = storedResults[opId];
    if (stored != null) {
      // 054: stored result returned verbatim, op NOT re-applied.
      return {...stored, 'already_applied': true};
    }
    final result = _apply(params);
    storedResults[opId] = result;
    return result;
  }

  Map<String, dynamic> _apply(Map<String, Object?> params) {
    final entity = '${params['p_entity']}';
    final id = '${params['p_entity_id']}';
    final op = '${params['p_op']}';
    final base = (params['p_base_revision'] as num?)?.toInt() ?? 0;
    final payload =
        Map<String, dynamic>.from(params['p_payload'] as Map? ?? const {});
    final financial = _financial.contains(entity);
    final key = '$entity/$id';
    final existing = rows[key];

    if (op == 'insert') {
      if (existing != null && existing['deleted_at'] == null) {
        return {
          'ok': false,
          'reason': 'already_exists',
          'server_revision': existing['revision'],
          'server_row': existing,
          'financial': financial,
        };
      }
      rows[key] = {
        'id': id,
        'tenant_id': _tenant,
        'deleted_at': null,
        ...payload,
        'revision': 1,
      };
      return {'ok': true, 'new_revision': 1, 'id': id};
    }

    if (existing == null) return {'ok': false, 'reason': 'not_found'};
    if (existing['deleted_at'] != null) {
      return {
        'ok': false,
        'reason': op == 'delete' ? 'already_deleted' : 'deleted',
        'server_revision': existing['revision'],
        'server_row': existing,
        'financial': financial,
      };
    }
    if (existing['revision'] != base) {
      return {
        'ok': false,
        'reason': 'conflict',
        'server_revision': existing['revision'],
        'server_row': existing,
        'financial': financial,
      };
    }
    final newRev = (existing['revision'] as int) + 1;
    if (op == 'delete') {
      existing['deleted_at'] = '2026-12-13T00:00:00Z';
    } else {
      existing.addAll(payload);
    }
    existing['revision'] = newRev;
    return {'ok': true, 'new_revision': newRev};
  }

  @override
  Future<ServerRowFetch> fetchRow(
      String table, String tenantId, String id) async {
    if (failFetch) return const ServerRowFetchFailed();
    // Tests only use entities whose server table == entity name.
    final r = rows['$table/$id'];
    if (r == null) return const ServerRowAbsent();
    return ServerRowFound(Map<String, dynamic>.from(r));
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

adb.AppDatabase _openDb() {
  final db = adb.AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  return db;
}

SyncEngine _engine(adb.AppDatabase db, _FakeServer server) => SyncEngine(
      db: db,
      tenantId: _tenant,
      transport: server,
      isOnlineOverride: () async => true,
    );

Future<List<Map<String, dynamic>>> _queue(
    adb.AppDatabase db, String entityId) async {
  final rows = await db.customSelect(
    'SELECT * FROM sync_queue WHERE entity_id = ? ORDER BY rowid',
    variables: [Variable.withString(entityId)],
  ).get();
  return rows.map((r) => Map<String, dynamic>.from(r.data)).toList();
}

Future<int> _conflictCount(adb.AppDatabase db) async {
  final rows =
      await db.customSelect('SELECT COUNT(*) AS c FROM sync_conflicts').get();
  return (rows.first.data['c'] as num).toInt();
}

Future<void> _insertQueueRow(
  adb.AppDatabase db, {
  required String operationId,
  required String entity,
  required String entityId,
  String operation = 'update',
  Map<String, dynamic> payload = const {},
  int baseRevision = 0,
  String status = 'pending',
}) async {
  await db.customInsert(
    'INSERT INTO sync_queue (operation_id, tenant_id, entity, entity_id, '
    'operation, payload_json, base_revision, created_at, sync_status, '
    'retry_count, last_error, next_retry_at) '
    'VALUES (?, ?, ?, ?, ?, ?, ?, 1000, ?, 0, NULL, NULL)',
    variables: [
      Variable.withString(operationId),
      Variable.withString(_tenant),
      Variable.withString(entity),
      Variable.withString(entityId),
      Variable.withString(operation),
      Variable.withString(jsonEncode({'tenant_id': _tenant, ...payload})),
      Variable.withInt(baseRevision),
      Variable.withString(status),
    ],
  );
}

Future<int> _insertConflict(
  adb.AppDatabase db, {
  required String entity,
  required String entityId,
  required String operationId,
  bool financial = false,
  int serverRevision = 5,
  Map<String, dynamic> localPayload = const {},
}) async {
  final local = jsonEncode({
    'id': entityId,
    'tenant_id': _tenant,
    ...localPayload,
    '_op': 'update',
    '_reason': 'conflict',
    '_financial': financial,
    '_operation_id': operationId,
  });
  return db.customInsert(
    'INSERT INTO sync_conflicts (tenant_id, entity, entity_id, '
    'local_payload_json, server_payload_json, server_revision, '
    'created_at, resolved) VALUES (?, ?, ?, ?, ?, ?, 1000, 0)',
    variables: [
      Variable.withString(_tenant),
      Variable.withString(entity),
      Variable.withString(entityId),
      Variable.withString(local),
      Variable.withString(''),
      Variable.withInt(serverRevision),
    ],
  );
}

Future<bool> _conflictResolved(adb.AppDatabase db, int id) async {
  final rows = await db.customSelect(
    'SELECT resolved FROM sync_conflicts WHERE id = ?',
    variables: [Variable.withInt(id)],
  ).get();
  return ((rows.first.data['resolved'] as num?)?.toInt() ?? 0) == 1;
}

/// retryDeadLetter/retryAll/resolve* kick syncNow fire-and-forget;
/// poll instead of sleeping a fixed (flaky) duration.
Future<void> _waitFor(Future<bool> Function() cond, String what) async {
  for (var i = 0; i < 200; i++) {
    if (await cond()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('timed out waiting for $what');
}

void main() {
  group('SYNC-C2 — chained offline ops re-base on markDone', () {
    test('payment draft -> post enqueued offline both apply, in order',
        () async {
      final db = _openDb();
      final server = _FakeServer();
      final engine = _engine(db, server);

      await SyncEngine.writeLocalRow(db,
          table: 'payments',
          id: 'p1',
          tenantId: _tenant,
          indexed: const {},
          data: const {'id': 'p1', 'status': 'posted', 'amount': 500});
      // Both ops enqueued offline against server_revision 0 — exactly
      // what recordPayment does (draft create, then post update).
      await SyncQueue.enqueue(db,
          tenantId: _tenant,
          entity: 'payments',
          entityId: 'p1',
          operation: 'create',
          payload: const {
            'id': 'p1',
            'tenant_id': _tenant,
            'status': 'draft',
            'amount': 500,
          },
          baseRevision: 0);
      await SyncQueue.enqueue(db,
          tenantId: _tenant,
          entity: 'payments',
          entityId: 'p1',
          operation: 'update',
          payload: const {
            'id': 'p1',
            'tenant_id': _tenant,
            'status': 'posted',
            'amount': 500,
          },
          baseRevision: 0);

      await engine.pushOnce();

      final q = await _queue(db, 'p1');
      expect(q.map((r) => r['sync_status']), ['done', 'done'],
          reason: 'the post op must not park as a financial conflict');
      expect(await _conflictCount(db), 0);
      expect(server.row('payments', 'p1')!['status'], 'posted');
      expect(server.row('payments', 'p1')!['revision'], 2);
      // Second op went out re-based onto the revision the first created.
      expect(
          server.applyCalls.map((c) => c['p_base_revision']).toList(), [0, 1]);
      expect(server.applyCalls.map((c) => c['p_op']).toList(),
          ['insert', 'update']);
    });

    test('income draft -> approved -> posted three-op chain applies', () async {
      final db = _openDb();
      final server = _FakeServer();
      final engine = _engine(db, server);

      await SyncEngine.writeLocalRow(db,
          table: 'income',
          id: 'i1',
          tenantId: _tenant,
          indexed: const {},
          data: const {'id': 'i1', 'status': 'posted', 'amount': 900});
      for (final (op, status) in [
        ('create', 'draft'),
        ('update', 'approved'),
        ('update', 'posted'),
      ]) {
        await SyncQueue.enqueue(db,
            tenantId: _tenant,
            entity: 'income',
            entityId: 'i1',
            operation: op,
            payload: {
              'id': 'i1',
              'tenant_id': _tenant,
              'status': status,
              'amount': 900,
            },
            baseRevision: 0);
      }

      await engine.pushOnce();

      final q = await _queue(db, 'i1');
      expect(q.map((r) => r['sync_status']), ['done', 'done', 'done']);
      expect(await _conflictCount(db), 0);
      expect(server.row('income', 'i1')!['status'], 'posted');
      expect(server.row('income', 'i1')!['revision'], 3);
      expect(server.applyCalls.map((c) => c['p_base_revision']).toList(),
          [0, 1, 2]);
    });

    // Wave F (N4): per-record head-of-line blocking supersedes the
    // old overtake expectation — the newer op now WAITS behind the
    // failed earlier op instead of applying first, so the older
    // snapshot can never conflict-park over newer work.
    test('earlier failed op blocks newer op; order preserved, newer wins',
        () async {
      final db = _openDb();
      final server = _FakeServer()
        ..seed('payments', 'p1', 1, {'status': 'draft', 'amount': 100});
      final engine = _engine(db, server);

      await SyncEngine.writeLocalRow(db,
          table: 'payments',
          id: 'p1',
          tenantId: _tenant,
          indexed: const {},
          data: const {'id': 'p1', 'status': 'draft', 'amount': 222});
      // op1 (older snapshot) then op2 (newer), both based on revision 1.
      await SyncQueue.enqueue(db,
          tenantId: _tenant,
          entity: 'payments',
          entityId: 'p1',
          operation: 'update',
          payload: const {
            'id': 'p1',
            'tenant_id': _tenant,
            'status': 'draft',
            'amount': 111,
          },
          baseRevision: 1);
      await SyncQueue.enqueue(db,
          tenantId: _tenant,
          entity: 'payments',
          entityId: 'p1',
          operation: 'update',
          payload: const {
            'id': 'p1',
            'tenant_id': _tenant,
            'status': 'draft',
            'amount': 222,
          },
          baseRevision: 1);
      final queued = await _queue(db, 'p1');
      server.failOnceOpIds.add('${queued.first['operation_id']}');

      await engine.pushOnce(); // op1 transport-fails, op2 must wait
      var q = await _queue(db, 'p1');
      expect(q[0]['sync_status'], 'failed');
      expect(q[0]['base_revision'], 1,
          reason: 'older snapshot must keep its stale base');
      expect(q[1]['sync_status'], 'pending',
          reason: 'head-of-line: newer op waits behind failed earlier op');
      expect(server.row('payments', 'p1')!['amount'], 100);

      // Backoff expires: op1 retries and applies (111, rev 2), then
      // op2 drains in order re-based onto rev 2 (222, rev 3). The
      // newer amount wins; nothing conflict-parks.
      await db.customUpdate('UPDATE sync_queue SET next_retry_at = 0 '
          "WHERE sync_status IN ('failed', 'pending')");
      await engine.pushOnce();
      q = await _queue(db, 'p1');
      expect(q.map((r) => r['sync_status']), ['done', 'done']);
      expect(await _conflictCount(db), 0);
      expect(server.row('payments', 'p1')!['amount'], 222);
      expect(server.row('payments', 'p1')!['revision'], 3);
    });
  });

  group('SYNC-H1 — dead-letter retry mints fresh operation_id + re-bases', () {
    test('retry applies instead of replaying the stored failure', () async {
      final db = _openDb();
      final server = _FakeServer()
        ..seed('payments', 'p1', 3, {'status': 'draft', 'amount': 100});
      final engine = _engine(db, server);

      await SyncEngine.writeLocalRow(db,
          table: 'payments',
          id: 'p1',
          tenantId: _tenant,
          indexed: const {},
          data: const {'id': 'p1', 'status': 'posted', 'amount': 999});
      await db.customUpdate(
          'UPDATE payments SET server_revision = 3 WHERE id = ?',
          variables: [Variable.withString('p1')]);
      await _insertQueueRow(db,
          operationId: 'old-op-1',
          entity: 'payments',
          entityId: 'p1',
          payload: const {'id': 'p1', 'status': 'posted', 'amount': 999},
          baseRevision: 1,
          status: 'dead_letter');
      // The server already stored this op's conflict (054) — replaying
      // the same operation_id would return it verbatim forever.
      server.storedResults['old-op-1'] = {
        'ok': false,
        'reason': 'conflict',
        'server_revision': 3,
        'financial': true,
      };

      await engine.retryDeadLetter('old-op-1');
      // Done queue rows are purged, so wait on the server state.
      await _waitFor(() async => server.row('payments', 'p1')!['amount'] == 999,
          'retried dead letter to apply');

      expect(server.row('payments', 'p1')!['revision'], 4);
      final sent = server.applyCalls
          .where((c) => c['p_operation_id'] != 'old-op-1')
          .toList();
      expect(sent.single['p_base_revision'], 3,
          reason: 'retry re-bases onto the current server revision');
      expect(server.applyCalls.where((c) => c['p_operation_id'] == 'old-op-1'),
          isEmpty,
          reason: 'the stored-failure id is never re-sent');
    });

    test('retry refuses an op parked for conflict review', () async {
      final db = _openDb();
      final server = _FakeServer()
        ..seed('payments', 'p1', 2, {'status': 'posted', 'amount': 100});
      final engine = _engine(db, server);

      await _insertQueueRow(db,
          operationId: 'parked-op',
          entity: 'payments',
          entityId: 'p1',
          payload: const {'id': 'p1', 'status': 'posted', 'amount': 999},
          baseRevision: 1,
          status: 'dead_letter');
      await _insertConflict(db,
          entity: 'payments',
          entityId: 'p1',
          operationId: 'parked-op',
          financial: true,
          serverRevision: 2);

      await expectLater(engine.retryDeadLetter('parked-op'), throwsStateError);
      final q = await _queue(db, 'p1');
      expect(q.single['sync_status'], 'dead_letter');
      expect(q.single['operation_id'], 'parked-op');
      expect(server.applyCalls, isEmpty,
          reason: 'financial review must not be bypassed by retry');
      expect(server.row('payments', 'p1')!['amount'], 100);
    });

    test('retryAll retries the rest, skips review-parked, throws honestly',
        () async {
      final db = _openDb();
      final server = _FakeServer()
        ..seed('students', 's2', 1, {'name': 'Server Two'});
      final engine = _engine(db, server);

      await _insertQueueRow(db,
          operationId: 'parked-op',
          entity: 'students',
          entityId: 's1',
          payload: const {'id': 's1', 'name': 'Local One'},
          baseRevision: 1,
          status: 'dead_letter');
      await _insertConflict(db,
          entity: 'students', entityId: 's1', operationId: 'parked-op');
      await _insertQueueRow(db,
          operationId: 'retryable-op',
          entity: 'students',
          entityId: 's2',
          payload: const {'id': 's2', 'name': 'Local Two'},
          baseRevision: 1,
          status: 'dead_letter');

      await expectLater(engine.retryAllDeadLetters(), throwsStateError);
      await _waitFor(
          () async => server.row('students', 's2')!['name'] == 'Local Two',
          'retryable dead letter to apply');

      final parked = await _queue(db, 's1');
      expect(parked.single['sync_status'], 'dead_letter');
      expect(parked.single['operation_id'], 'parked-op');
      expect(server.row('students', 's2')!['name'], 'Local Two');
      expect(server.row('students', 's2')!['revision'], 2);
    });
  });

  group('SYNC-H2 — keep-server never deletes on a failed fetch', () {
    Future<
        ({
          adb.AppDatabase db,
          _FakeServer server,
          SyncEngine engine,
          int conflictId
        })> setup() async {
      final db = _openDb();
      final server = _FakeServer();
      final engine = _engine(db, server);
      await SyncEngine.writeLocalRow(db,
          table: 'students',
          id: 's1',
          tenantId: _tenant,
          indexed: const {'name': 'Local Name'},
          data: const {'id': 's1', 'name': 'Local Name'});
      await _insertQueueRow(db,
          operationId: 'parked-op',
          entity: 'students',
          entityId: 's1',
          payload: const {'id': 's1', 'name': 'Local Name'},
          baseRevision: 4,
          status: 'dead_letter');
      final conflictId = await _insertConflict(db,
          entity: 'students',
          entityId: 's1',
          operationId: 'parked-op',
          localPayload: const {'name': 'Local Name'});
      return (db: db, server: server, engine: engine, conflictId: conflictId);
    }

    test('transient fetch failure keeps local row, conflict and parked op',
        () async {
      final s = await setup();
      s.server.failFetch = true;

      await expectLater(
          s.engine.resolveConflictKeepServer(s.conflictId), throwsStateError);

      final local = await LocalRows.byId(s.db, 'students', _tenant, 's1');
      expect(local, isNotNull, reason: 'local row must survive a hiccup');
      expect((local!['_data'] as Map)['name'], 'Local Name');
      expect(await _conflictResolved(s.db, s.conflictId), isFalse);
      final q = await _queue(s.db, 's1');
      expect(q.single['sync_status'], 'dead_letter');

      // Once the fetch works, keep-server applies the server row.
      s.server.failFetch = false;
      s.server.seed('students', 's1', 5, {'name': 'Server Name'});
      await s.engine.resolveConflictKeepServer(s.conflictId);
      final after = await LocalRows.byId(s.db, 'students', _tenant, 's1');
      expect((after!['_data'] as Map)['name'], 'Server Name');
      expect(await _conflictResolved(s.db, s.conflictId), isTrue);
      expect((await _queue(s.db, 's1')).single['sync_status'], 'done');
    });

    test('confirmed-absent server row still converges as deleted', () async {
      final s = await setup();
      // No server row seeded and fetch succeeds -> ServerRowAbsent.
      await s.engine.resolveConflictKeepServer(s.conflictId);
      expect(await LocalRows.byId(s.db, 'students', _tenant, 's1'), isNull);
      expect(await _conflictResolved(s.db, s.conflictId), isTrue);
      expect((await _queue(s.db, 's1')).single['sync_status'], 'done');
    });

    test('retry-local on failed fetch throws and keeps the conflict open',
        () async {
      final s = await setup();
      s.server.failFetch = true;
      await expectLater(
          s.engine.resolveConflictRetryLocal(s.conflictId), throwsStateError);
      expect(await _conflictResolved(s.db, s.conflictId), isFalse);
      // No new op was enqueued on a guessed base revision.
      expect((await _queue(s.db, 's1')).length, 1);
    });

    test('retry-local with server row gone re-creates instead of deleting',
        () async {
      final db = _openDb();
      final server = _FakeServer();
      final engine = _engine(db, server);
      await SyncEngine.writeLocalRow(db,
          table: 'students',
          id: 's1',
          tenantId: _tenant,
          indexed: const {'name': 'Local Name'},
          data: const {'id': 's1', 'name': 'Local Name'});
      await _insertQueueRow(db,
          operationId: 'parked-op',
          entity: 'students',
          entityId: 's1',
          payload: const {'id': 's1', 'name': 'Local Name'},
          baseRevision: 4,
          status: 'dead_letter');
      final conflictId = await _insertConflict(db,
          entity: 'students',
          entityId: 's1',
          operationId: 'parked-op',
          serverRevision: 0,
          localPayload: const {'name': 'Local Name'});

      await engine.resolveConflictRetryLocal(conflictId);
      await _waitFor(() async => server.row('students', 's1') != null,
          'local row to be re-created on the server');
      expect(server.row('students', 's1')!['name'], 'Local Name');
      expect(server.row('students', 's1')!['revision'], 1);
      expect(await _conflictResolved(db, conflictId), isTrue);
      expect(await LocalRows.byId(db, 'students', _tenant, 's1'), isNotNull,
          reason: 'the record the user kept must not be deleted');
    });
  });

  group('SYNC-C4 — manual ledger (transactions) sync path restored', () {
    test('migration 081 restores permission case + manual-ledger guard', () {
      final sql = File('supabase/migrations/081_manual_ledger_sync.sql')
          .readAsStringSync();
      // Permission map: the original 032 case, back after 034 removed it.
      expect(sql, contains("WHEN 'transactions' THEN CASE p_op"));
      expect(sql, contains("WHEN 'insert' THEN 'finance.create'"));
      expect(sql, contains("WHEN 'update' THEN 'finance.update'"));
      expect(sql, contains("WHEN 'delete' THEN 'finance.delete'"));
      // Whitelist + financial classification stay (068 body).
      expect(sql, contains("WHEN 'transactions'         THEN v_entity"));
      // Guard: draft-only manual inserts, draft-manual-only edits,
      // trigger rows immutable, provenance server-stamped.
      expect(sql, contains('forbidden:manual_ledger_must_start_draft'));
      expect(sql, contains('forbidden:manual_ledger_reference_type'));
      expect(sql, contains('forbidden:ledger_row_not_manual'));
      expect(sql, contains('forbidden:manual_ledger_not_draft'));
      expect(sql, contains("'reference_type', 'manual'"));
      expect(sql, contains("'081_manual_ledger_sync'"));
      // Client registration was already present and stays financial.
      expect(financialEntities, contains('transactions'));
    });

    test('manual ledger draft -> post chain applies in order', () async {
      final db = _openDb();
      final server = _FakeServer();
      final engine = _engine(db, server);

      await SyncEngine.writeLocalRow(db,
          table: 'transactions',
          id: 'tx1',
          tenantId: _tenant,
          indexed: const {},
          data: const {
            'id': 'tx1',
            'kind': 'income',
            'category': 'donation',
            'amount': 500,
            'reference_type': 'manual',
            'status': 'posted',
          });
      await SyncQueue.enqueue(db,
          tenantId: _tenant,
          entity: 'transactions',
          entityId: 'tx1',
          operation: 'create',
          payload: const {
            'id': 'tx1',
            'tenant_id': _tenant,
            'kind': 'income',
            'category': 'donation',
            'amount': 500,
            'reference_type': 'manual',
            'status': 'draft',
          },
          baseRevision: 0);
      await SyncQueue.enqueue(db,
          tenantId: _tenant,
          entity: 'transactions',
          entityId: 'tx1',
          operation: 'update',
          payload: const {
            'id': 'tx1',
            'tenant_id': _tenant,
            'kind': 'income',
            'category': 'donation',
            'amount': 500,
            'reference_type': 'manual',
            'status': 'posted',
          },
          baseRevision: 0);

      await engine.pushOnce();

      final q = await _queue(db, 'tx1');
      expect(q.map((r) => r['sync_status']), ['done', 'done']);
      expect(await _conflictCount(db), 0);
      expect(server.row('transactions', 'tx1')!['status'], 'posted');
      expect(server.row('transactions', 'tx1')!['revision'], 2);
    });
  });
}
