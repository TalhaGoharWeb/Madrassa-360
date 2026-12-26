// Sweep W2 sync/edge regressions:
//
//   #2  already_exists insert rebases as UPDATE (financial fee
//       upsert path + normal local-newer path + retry-local).
//   #3  'fees' is a financial entity client-side.
//   #6  forbidden:* parks immediately (no retry burn, no auth pause).
//   #1  invalid_input:22P02 parks immediately; classifier pinned.
//   #7  not_found with lost membership must NOT delete local data.
//   #8  quarantined tombstone shapes replay as deletes, not zombies.
//   #9  discard dead letter resets pull watermarks.
//   #12 FK-defer matches FK column -> parent entity only.
//   #19 legacy ops in in_progress with expired/null lease quarantine.

import 'dart:convert';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/sync/sync_engine.dart';
import 'package:madrasa_360/data/local/app_database.dart' as adb;
import 'package:supabase_flutter/supabase_flutter.dart';

const _tenant = 't1';

/// Scripted transport: applyOp answers from [script] (FIFO), then
/// ok; fetchRow answers from [fetchScript], then absent.
class _FakeTransport implements SyncTransport {
  final List<Map<String, dynamic>?> script = [];
  final List<ServerRowFetch> fetchScript = [];
  final List<Map<String, Object?>> applyCalls = [];

  @override
  Future<Map<String, dynamic>?> applyOp(Map<String, Object?> params) async {
    applyCalls.add(params);
    if (script.isNotEmpty) return script.removeAt(0);
    return {'ok': true, 'new_revision': 99};
  }

  @override
  Future<ServerRowFetch> fetchRow(
      String table, String tenantId, String id) async {
    if (fetchScript.isNotEmpty) return fetchScript.removeAt(0);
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

adb.AppDatabase _openDb() {
  final db = adb.AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  return db;
}

SyncEngine _engine(
  adb.AppDatabase db,
  _FakeTransport transport, {
  Future<bool?> Function()? membership,
}) =>
    SyncEngine(
      db: db,
      tenantId: _tenant,
      transport: transport,
      isOnlineOverride: () async => true,
      membershipCheckOverride: membership,
    );

Future<void> _enqueue(
  adb.AppDatabase db, {
  required String entity,
  required String entityId,
  String operation = 'create',
  Map<String, dynamic> payload = const {},
  int baseRevision = 0,
}) =>
    SyncQueue.enqueue(
      db,
      tenantId: _tenant,
      entity: entity,
      entityId: entityId,
      operation: operation,
      payload: {'id': entityId, 'tenant_id': _tenant, ...payload},
      baseRevision: baseRevision,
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

void main() {
  group('#3 fees financial', () {
    test('financialEntities contains fees', () {
      expect(financialEntities, contains('fees'));
      expect(isFinancialConflict(serverFinancialFlag: false, entity: 'fees'),
          isTrue);
    });
  });

  group('#2 already_exists rebase', () {
    test('financial fee upsert create rebases as update, no park', () async {
      final db = _openDb();
      final transport = _FakeTransport()
        ..script.addAll([
          {
            'ok': false,
            'reason': 'already_exists',
            'server_revision': 3,
            'server_row': {'id': 'f1', 'revision': 3},
            'financial': true,
          },
          {'ok': true, 'new_revision': 4},
        ]);
      final engine = _engine(db, transport);
      await _enqueue(db,
          entity: 'fees', entityId: 'f1', payload: {'amount_due': 100});

      await engine.pushOnce();

      expect(transport.applyCalls, hasLength(2));
      expect(transport.applyCalls[0]['p_op'], 'insert');
      expect(transport.applyCalls[1]['p_op'], 'update',
          reason: 'rebase must not re-insert');
      expect(transport.applyCalls[1]['p_base_revision'], 3);
      expect((await _queue(db, 'f1')).single['sync_status'], 'done');
      expect(await _conflictCount(db), 0);
    });

    test('financial already_exists retry still conflicting parks', () async {
      final db = _openDb();
      final transport = _FakeTransport()
        ..script.addAll([
          {
            'ok': false,
            'reason': 'already_exists',
            'server_revision': 3,
            'server_row': {'id': 'f1', 'revision': 3},
            'financial': true,
          },
          {
            'ok': false,
            'reason': 'conflict',
            'server_revision': 5,
            'server_row': {'id': 'f1', 'revision': 5},
            'financial': true,
          },
        ]);
      final engine = _engine(db, transport);
      await _enqueue(db, entity: 'fees', entityId: 'f1');

      await engine.pushOnce();

      expect((await _queue(db, 'f1')).single['sync_status'], 'dead_letter');
      expect(await _conflictCount(db), 1);
    });

    test('normal entity local-newer already_exists rebases as update',
        () async {
      final db = _openDb();
      // Clock-relative stamps (wave_c pattern): the engine samples
      // real localNow and corrects the local edit onto the server
      // clock via server_time, so fixed calendar dates rot as real
      // time passes — a scripted server_time in the past reads as a
      // device clock days ahead and the corrected local edit stops
      // being newer than the server row. Keep the original gaps:
      // server edited 13d ago, local edit 1d ago, server_time now.
      final serverNow = DateTime.now().toUtc();
      final transport = _FakeTransport()
        ..script.addAll([
          {
            'ok': false,
            'reason': 'already_exists',
            'server_revision': 2,
            'server_row': {
              'id': 's1',
              'revision': 2,
              'updated_at': serverNow
                  .subtract(const Duration(days: 13))
                  .toIso8601String(),
            },
            'financial': false,
            'server_time': serverNow.toIso8601String(),
          },
          {'ok': true, 'new_revision': 3},
        ]);
      final engine = _engine(db, transport);
      await SyncEngine.writeLocalRow(db,
          table: 'students',
          id: 's1',
          tenantId: _tenant,
          indexed: const {'name': 'A'},
          data: const {'id': 's1', 'name': 'A'});
      await _enqueue(db, entity: 'students', entityId: 's1', payload: {
        'name': 'A',
        'updated_at':
            serverNow.subtract(const Duration(days: 1)).toIso8601String(),
      });

      await engine.pushOnce();

      expect(transport.applyCalls[1]['p_op'], 'update');
      expect(transport.applyCalls[1]['p_base_revision'], 2);
      expect((await _queue(db, 's1')).single['sync_status'], 'done');
      expect(await _conflictCount(db), 0);
    });

    test('retry-local on a create conflict enqueues update on fresh base',
        () async {
      final db = _openDb();
      final transport = _FakeTransport()
        ..fetchScript.add(const ServerRowFound(
            {'id': 's1', 'tenant_id': _tenant, 'revision': 7}));
      final engine = _engine(db, transport);
      // Parked create conflict + its dead-letter queue row.
      await db.customInsert(
        'INSERT INTO sync_queue (operation_id, tenant_id, entity, entity_id, '
        'operation, payload_json, base_revision, created_at, sync_status, '
        'retry_count, last_error, next_retry_at) '
        "VALUES ('op1', ?, 'students', 's1', 'create', '{}', 0, 1000, "
        "'dead_letter', 0, NULL, NULL)",
        variables: [Variable.withString(_tenant)],
      );
      final conflictId = await db.customInsert(
        'INSERT INTO sync_conflicts (tenant_id, entity, entity_id, '
        'local_payload_json, server_payload_json, server_revision, '
        'created_at, resolved) VALUES (?, ?, ?, ?, ?, ?, 1000, 0)',
        variables: [
          Variable.withString(_tenant),
          Variable.withString('students'),
          Variable.withString('s1'),
          Variable.withString(jsonEncode({
            'id': 's1',
            'tenant_id': _tenant,
            'name': 'Local',
            '_op': 'create',
            '_reason': 'already_exists',
            '_financial': false,
            '_operation_id': 'op1',
          })),
          Variable.withString(''),
          Variable.withInt(2),
        ],
      );

      await engine.resolveConflictRetryLocal(conflictId);

      final q = await _queue(db, 's1');
      final retry = q.firstWhere((r) => r['operation_id'] != 'op1');
      expect(retry['operation'], 'update',
          reason: 'create against existing row must become update');
      expect(retry['base_revision'], 7);
      expect(retry['sync_status'], 'pending');
    });
  });

  group('#6/#1 immediate parking', () {
    test('forbidden:not_member parks dead-letter, no retry burn, no pause',
        () async {
      final db = _openDb();
      final transport = _FakeTransport()
        ..script.add({'ok': false, 'reason': 'forbidden:not_member'});
      final engine = _engine(db, transport);
      await _enqueue(db, entity: 'students', entityId: 's1');

      await engine.pushOnce();

      final row = (await _queue(db, 's1')).single;
      expect(row['sync_status'], 'dead_letter');
      expect(row['retry_count'], 0);
      expect('${row['last_error']}', contains('اجازت'));
      expect(engine.authPaused, isFalse);
    });

    test('invalid_input:22P02 parks dead-letter immediately', () async {
      final db = _openDb();
      final transport = _FakeTransport()
        ..script.add({'ok': false, 'reason': 'invalid_input:22P02'});
      final engine = _engine(db, transport);
      await _enqueue(db, entity: 'fees', entityId: '');

      await engine.pushOnce();

      final row = (await _queue(db, '')).single;
      expect(row['sync_status'], 'dead_letter');
      expect(row['retry_count'], 0);
    });

    test('22P02 classifier', () {
      expect(
        SupabaseSyncTransport.isInvalidInputError(const PostgrestException(
            message: 'invalid input syntax for type uuid: ""', code: '22P02')),
        isTrue,
      );
      expect(
        SupabaseSyncTransport.isInvalidInputError(
            const PostgrestException(message: 'duplicate key', code: '23505')),
        isFalse,
      );
      expect(isForbiddenReason('forbidden:scope'), isTrue);
      expect(isForbiddenReason('conflict'), isFalse);
    });
  });

  group('#7 not_found membership conflation', () {
    Future<adb.AppDatabase> seeded() async {
      final db = _openDb();
      await SyncEngine.writeLocalRow(db,
          table: 'students',
          id: 's1',
          tenantId: _tenant,
          indexed: const {'name': 'A'},
          data: const {'id': 's1', 'name': 'A'});
      await _enqueue(db,
          entity: 'students',
          entityId: 's1',
          operation: 'update',
          payload: {'name': 'B'},
          baseRevision: 1);
      return db;
    }

    Future<bool> localExists(adb.AppDatabase db) async {
      final rows =
          await db.customSelect("SELECT 1 FROM students WHERE id = 's1'").get();
      return rows.isNotEmpty;
    }

    test('not a member: local row kept, queue paused, op released', () async {
      final db = await seeded();
      final transport = _FakeTransport()
        ..script.add({'ok': false, 'reason': 'not_found'});
      final engine = _engine(db, transport, membership: () async => false);

      await engine.pushOnce();

      expect(await localExists(db), isTrue,
          reason: 'membership loss must not delete local data');
      expect((await _queue(db, 's1')).single['sync_status'], 'pending');
      expect(engine.authPaused, isTrue);
    });

    test('member: row truly absent, converge-delete as before', () async {
      final db = await seeded();
      final transport = _FakeTransport()
        ..script.add({'ok': false, 'reason': 'not_found'});
      final engine = _engine(db, transport, membership: () async => true);

      await engine.pushOnce();

      expect(await localExists(db), isFalse);
      expect((await _queue(db, 's1')).single['sync_status'], 'done');
    });

    test('membership unknown: backoff, never delete on a guess', () async {
      final db = await seeded();
      final transport = _FakeTransport()
        ..script.add({'ok': false, 'reason': 'not_found'});
      final engine = _engine(db, transport, membership: () async => null);

      await engine.pushOnce();

      expect(await localExists(db), isTrue);
      expect((await _queue(db, 's1')).single['sync_status'], 'failed');
    });
  });

  group('#12 FK-defer parent matching', () {
    test('fkParentRefs only maps known FK columns', () {
      final refs = fkParentRefs({
        'id': 'x',
        'student_id': 's1',
        'class_id': 'c1',
        'phone': '03001234567',
        'roll_no': 's1',
        'name': 'c1',
        'invoice_id': '',
        'timing_id': 't9',
      });
      expect(refs, [('students', 's1'), ('classes', 'c1')]);
    });

    test('unrelated queued id equal to a text field does not defer', () async {
      final db = _openDb();
      final transport = _FakeTransport()
        ..script.add({'ok': false, 'reason': 'fk_parent_missing'});
      final engine = _engine(db, transport);
      // Non-done queued student whose id equals the payment
      // payload's phone string — the old any-string match deferred
      // on this. Dead-lettered so it is not pushed first.
      await db.customInsert(
        'INSERT INTO sync_queue (operation_id, tenant_id, entity, entity_id, '
        'operation, payload_json, base_revision, created_at, sync_status, '
        'retry_count, last_error, next_retry_at) '
        "VALUES ('op-phone', ?, 'students', '03001234567', 'create', '{}', "
        "0, 1000, 'dead_letter', 0, NULL, NULL)",
        variables: [Variable.withString(_tenant)],
      );
      await _enqueue(db,
          entity: 'payments',
          entityId: 'p1',
          payload: {'phone': '03001234567', 'student_id': 'missing-student'});

      await engine.pushOnce();

      final payment = (await _queue(db, 'p1')).single;
      expect(payment['sync_status'], 'failed',
          reason: 'genuine missing parent burns a retry, not a defer');
      expect('${payment['last_error']}', contains('موجود نہیں'));
    });

    test('queued parent of the matching entity defers without burn', () async {
      final db = _openDb();
      final transport = _FakeTransport()
        ..script.addAll([
          {'ok': false, 'reason': 'fk_parent_missing'},
        ]);
      final engine = _engine(db, transport);
      // Parent queued but dead-lettered (awaiting review) so it is
      // not pushed first in this cycle.
      await db.customInsert(
        'INSERT INTO sync_queue (operation_id, tenant_id, entity, entity_id, '
        'operation, payload_json, base_revision, created_at, sync_status, '
        'retry_count, last_error, next_retry_at) '
        "VALUES ('op-parent', ?, 'students', 's1', 'create', '{}', 0, 1000, "
        "'dead_letter', 0, NULL, NULL)",
        variables: [Variable.withString(_tenant)],
      );
      await _enqueue(db,
          entity: 'payments', entityId: 'p1', payload: {'student_id': 's1'});

      await engine.pushOnce();

      final payment = (await _queue(db, 'p1')).single;
      expect(payment['sync_status'], 'pending');
      expect(payment['retry_count'], 0);
      expect('${payment['last_error']}', contains('waiting for parent'));
    });
  });

  group('#9 discard reconvergence', () {
    test('discard resets live + tombstone watermarks', () async {
      final db = _openDb();
      final engine = _engine(db, _FakeTransport());
      await db.customInsert(
        'INSERT INTO sync_state (entity, tenant_id, last_server_version, '
        'last_pull_at) VALUES (?, ?, 500, 1000), (?, ?, 400, 1000)',
        variables: [
          Variable.withString('students'),
          Variable.withString(_tenant),
          Variable.withString('students#tomb'),
          Variable.withString(_tenant),
        ],
      );
      await db.customInsert(
        'INSERT INTO sync_queue (operation_id, tenant_id, entity, entity_id, '
        'operation, payload_json, base_revision, created_at, sync_status, '
        'retry_count, last_error, next_retry_at) '
        "VALUES ('op1', ?, 'students', 's1', 'update', '{}', 1, 1000, "
        "'dead_letter', 10, 'x', NULL)",
        variables: [Variable.withString(_tenant)],
      );

      await engine.discardDeadLetter('op1');

      final rows = await db
          .customSelect(
              'SELECT entity, last_server_version FROM sync_state ORDER BY entity')
          .get();
      expect(rows.map((r) => r.data['last_server_version']), [0, 0]);
      expect(await _queue(db, 's1'), isEmpty);
    });
  });

  group('#8 quarantined tombstones', () {
    PullQuarantineEntry entry(Map<String, dynamic> payload) =>
        PullQuarantineEntry(
          entity: 'students',
          entityId: 's1',
          serverVersion: 5,
          payload: payload,
          error: 'x',
          createdAtMs: 1000,
          attempts: 0,
          lastAttemptAtMs: null,
        );

    test('tombstone shapes recognised, live rows are not', () {
      expect(
          entry({'id': 's1', 'deleted_at': '2026-12-01'}).isTombstone, isTrue);
      expect(
          entry({'id': 's1', 'server_version': 5, '_tombstone': true})
              .isTombstone,
          isTrue);
      // Legacy quarantine shape (id + server_version only).
      expect(entry({'id': 's1', 'server_version': 5}).isTombstone, isTrue);
      expect(entry({'id': 's1', 'tenant_id': _tenant, 'name': 'A'}).isTombstone,
          isFalse);
    });
  });

  group('#19 legacy quarantine', () {
    test('in_progress legacy op with null lease is parked', () async {
      final db = _openDb();
      final engine = _engine(db, _FakeTransport());
      await db.customInsert(
        'INSERT INTO sync_queue (operation_id, tenant_id, entity, entity_id, '
        'operation, payload_json, base_revision, created_at, sync_status, '
        'retry_count, last_error, next_retry_at) '
        "VALUES ('op-legacy', ?, 'refunds', 'r1', 'create', '{}', 0, 1000, "
        "'in_progress', 0, NULL, NULL)",
        variables: [Variable.withString(_tenant)],
      );

      await engine.pushOnce();

      expect((await _queue(db, 'r1')).single['sync_status'], 'dead_letter');
    });
  });
}
