// Wave F (deep audit 2026-12-14, Area 2) push-side regressions:
//
//   * N3 — auth/permission failures pause the queue instead of
//     burning retries; backoff horizon reaches the 10-minute cap
//     (~half an hour of bad network, not ~75s to dead-letter).
//   * N4 — per-record head-of-line: a chained edit never overtakes
//     a failed post; re-basing an already-sent op mints a fresh
//     operation_id; operation_id_reuse re-queues under a fresh id
//     instead of dead-lettering with no conflict record.
//   * Retry-local completes the parked dead letter (no permanent
//     badge); discard releases blocked successors.
//   * Legacy refunds/discounts/scholarships (and unknown entities)
//     park visibly instead of aborting every cycle.
//   * FK-parent deferral is capped and parks with a visible reason.
//   * Canteen item edit does not write back stale stock.

import 'dart:convert';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/sync/sync_engine.dart';
import 'package:madrasa_360/data/local/app_database.dart' as adb;
import 'package:madrasa_360/data/models/canteen.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _FakeTransport implements SyncTransport {
  final List<Map<String, Object?>> applyCalls = [];
  Future<Map<String, dynamic>?> Function(Map<String, Object?>)? onApply;
  ServerRowFetch fetchResult = const ServerRowAbsent();

  /// Server-side operation_id → request fingerprint (086 semantics):
  /// a repeated id with a different fingerprint is operation_id_reuse.
  final Map<String, String> fingerprints = {};

  String _fingerprint(Map<String, Object?> p) =>
      '${p['p_entity']}|${p['p_entity_id']}|${p['p_op']}|'
      '${p['p_base_revision']}|${jsonEncode(p['p_payload'])}';

  @override
  Future<Map<String, dynamic>?> applyOp(Map<String, Object?> params) async {
    applyCalls.add(params);
    final opId = '${params['p_operation_id']}';
    final fp = _fingerprint(params);
    final seen = fingerprints[opId];
    if (seen != null && seen != fp) {
      return {'ok': false, 'reason': 'operation_id_reuse'};
    }
    fingerprints[opId] = fp;
    if (onApply != null) return onApply!(params);
    return {
      'ok': true,
      'new_revision': ((params['p_base_revision'] as num?)?.toInt() ?? 0) + 1,
    };
  }

  @override
  Future<ServerRowFetch> fetchRow(String t, String tenant, String id) async =>
      fetchResult;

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

Future<void> _enqueue(
  adb.AppDatabase db, {
  required String entity,
  required String entityId,
  String operation = 'create',
  Map<String, dynamic>? payload,
  int baseRevision = 0,
}) =>
    SyncQueue.enqueue(
      db,
      tenantId: 't1',
      entity: entity,
      entityId: entityId,
      operation: operation,
      payload: payload ?? {'id': entityId, 'tenant_id': 't1'},
      baseRevision: baseRevision,
    );

Future<List<Map<String, dynamic>>> _queue(adb.AppDatabase db) async {
  final rows =
      await db.customSelect('SELECT * FROM sync_queue ORDER BY rowid').get();
  return rows.map((r) => r.data).toList();
}

Future<void> _makeDue(adb.AppDatabase db) => db.customUpdate(
      'UPDATE sync_queue SET next_retry_at = 0 '
      "WHERE sync_status IN ('pending','failed')",
    );

void main() {
  group('N3 auth/permission classification + pause', () {
    test('classifier pins PGRST301/401/403/42501, rejects others', () {
      for (final code in ['PGRST301', 'PGRST302', '401', '403', '42501']) {
        expect(
          SupabaseSyncTransport.isAuthOrPermissionError(
            PostgrestException(message: 'x', code: code),
          ),
          isTrue,
          reason: code,
        );
      }
      expect(
        SupabaseSyncTransport.isAuthOrPermissionError(
          const PostgrestException(message: 'JWT expired'),
        ),
        isTrue,
      );
      expect(
        SupabaseSyncTransport.isAuthOrPermissionError(
          const PostgrestException(
              message: 'permission denied for table students'),
        ),
        isTrue,
      );
      for (final code in ['23503', 'PGRST202', '23505']) {
        expect(
          SupabaseSyncTransport.isAuthOrPermissionError(
            PostgrestException(message: 'x', code: code),
          ),
          isFalse,
          reason: code,
        );
      }
    });

    test('permission outcome pauses queue, burns no retry', () async {
      final db = _db();
      final t = _FakeTransport()
        ..onApply = (_) async => {'ok': false, 'reason': 'permission_denied'};
      await _enqueue(db, entity: 'students', entityId: 's1');
      await _enqueue(db, entity: 'students', entityId: 's2');

      final engine = _engine(db, t);
      await engine.pushOnce();

      expect(engine.authPaused, isTrue);
      final q = await _queue(db);
      expect(q.every((r) => r['sync_status'] == 'pending'), isTrue);
      expect(q.every((r) => r['retry_count'] == 0), isTrue,
          reason: 'no retry burned on a permission state');
    });

    test('backoff horizon: 5 failures no longer dead-letter', () async {
      // The 10-minute cap is now reachable on the curve.
      expect(backoffDelayMs(8, 1), 10 * 60 * 1000);
      expect(backoffDelayMs(20, 1), 10 * 60 * 1000);

      final db = _db();
      final t = _FakeTransport()..onApply = (_) async => null;
      await _enqueue(db, entity: 'students', entityId: 's1');
      final engine = _engine(db, t);

      for (var i = 0; i < 5; i++) {
        await _makeDue(db);
        await engine.pushOnce();
      }
      var q = (await _queue(db)).single;
      expect(q['sync_status'], 'failed',
          reason: 'bad network for 5 attempts must not dead-letter');
      expect(q['retry_count'], 5);

      for (var i = 0; i < 5; i++) {
        await _makeDue(db);
        await engine.pushOnce();
      }
      q = (await _queue(db)).single;
      expect(q['sync_status'], 'dead_letter');
      expect(q['retry_count'], 10);
    });
  });

  group('N4 head-of-line + fingerprint stability', () {
    test('draft → post (fails) → edit: edit waits, order preserved', () async {
      final db = _db();
      final t = _FakeTransport();
      var postAttempts = 0;
      t.onApply = (params) async {
        final payload = params['p_payload'] as Map;
        if (payload['status'] == 'posted' && postAttempts++ == 0) {
          return null; // transient transport failure on the post
        }
        return {
          'ok': true,
          'new_revision':
              ((params['p_base_revision'] as num?)?.toInt() ?? 0) + 1,
        };
      };
      await _enqueue(db,
          entity: 'payments',
          entityId: 'p1',
          payload: {'id': 'p1', 'tenant_id': 't1', 'status': 'draft'});
      await _enqueue(db,
          entity: 'payments',
          entityId: 'p1',
          operation: 'update',
          payload: {'id': 'p1', 'tenant_id': 't1', 'status': 'posted'});
      await _enqueue(db,
          entity: 'payments',
          entityId: 'p1',
          operation: 'update',
          payload: {'id': 'p1', 'tenant_id': 't1', 'status': 'edited'});

      final engine = _engine(db, t);
      await engine.pushOnce();

      final sentStatuses =
          t.applyCalls.map((c) => (c['p_payload'] as Map)['status']).toList();
      expect(sentStatuses, ['draft', 'posted'],
          reason: 'edit must not overtake the failed post');
      var q = await _queue(db);
      expect(q[0]['sync_status'], 'done');
      expect(q[1]['sync_status'], 'failed');
      expect(q[2]['sync_status'], 'pending');
      expect(q[2]['retry_count'], 0, reason: 'waiting burns nothing');

      await _makeDue(db);
      await engine.pushOnce();

      final allSent =
          t.applyCalls.map((c) => (c['p_payload'] as Map)['status']).toList();
      expect(allSent, ['draft', 'posted', 'posted', 'edited']);
      final editCall = t.applyCalls.last;
      expect(editCall['p_base_revision'], 2,
          reason: 'edit re-based onto the post revision');
      q = await _queue(db);
      expect(q.every((r) => r['sync_status'] == 'done'), isTrue);
      expect(q.any((r) => r['sync_status'] == 'dead_letter'), isFalse,
          reason: 'no operation_id_reuse dead letter');
    });

    test('re-basing an already-sent successor mints a fresh id', () async {
      final db = _db();
      final t = _FakeTransport();
      // Legacy state: edit was sent once (retry_count 1) under
      // 'edit-op' with base 0; the server recorded that fingerprint.
      t.fingerprints['edit-op'] = 'payments|p1|update|0|${jsonEncode({
            'id': 'p1',
            'tenant_id': 't1',
            'status': 'edited'
          })}';
      await db.customInsert(
        'INSERT INTO sync_queue (operation_id, tenant_id, entity, '
        'entity_id, operation, payload_json, base_revision, created_at, '
        'sync_status, retry_count) VALUES '
        "(?, 't1', 'payments', 'p1', 'create', ?, 0, 1, 'pending', 0), "
        "(?, 't1', 'payments', 'p1', 'update', ?, 0, 2, 'failed', 1)",
        variables: [
          Variable.withString('draft-op'),
          Variable.withString(
              jsonEncode({'id': 'p1', 'tenant_id': 't1', 'status': 'draft'})),
          Variable.withString('edit-op'),
          Variable.withString(
              jsonEncode({'id': 'p1', 'tenant_id': 't1', 'status': 'edited'})),
        ],
      );

      await _engine(db, t).pushOnce();

      final q = await _queue(db);
      expect(q.every((r) => r['sync_status'] == 'done'), isTrue,
          reason: 'edit applied under a fresh id, not reuse-dead-lettered');
      expect(q[1]['operation_id'], 'edit-op:rb1');
      expect(q[1]['base_revision'], 1);
    });

    test('operation_id_reuse re-queues under a fresh id', () async {
      final db = _db();
      final t = _FakeTransport();
      var calls = 0;
      t.onApply = (params) async {
        calls++;
        if (calls == 1) {
          return {'ok': false, 'reason': 'operation_id_reuse'};
        }
        return {'ok': true, 'new_revision': 1};
      };
      await _enqueue(db, entity: 'students', entityId: 's1');

      await _engine(db, t).pushOnce();

      final q = (await _queue(db)).single;
      expect(q['sync_status'], 'done');
      expect(t.applyCalls, hasLength(2));
      expect(
        t.applyCalls[0]['p_operation_id'],
        isNot(t.applyCalls[1]['p_operation_id']),
      );
    });
  });

  group('retry-local / discard cleanup', () {
    test('retry-local completes the parked dead letter', () async {
      final db = _db();
      final t = _FakeTransport()
        ..fetchResult = const ServerRowFound(
            {'id': 's1', 'tenant_id': 't1', 'revision': 5});
      await db.customInsert(
        'INSERT INTO sync_queue (operation_id, tenant_id, entity, '
        'entity_id, operation, payload_json, base_revision, created_at, '
        'sync_status, retry_count, last_error) VALUES '
        "(?, 't1', 'students', 's1', 'update', ?, 1, 1, 'dead_letter', 0, "
        "'held for review')",
        variables: [
          Variable.withString('parked-op'),
          Variable.withString(jsonEncode({'id': 's1', 'name': 'احمد'})),
        ],
      );
      await db.customInsert(
        'INSERT INTO sync_conflicts (tenant_id, entity, entity_id, '
        'local_payload_json, server_payload_json, server_revision, '
        'created_at, resolved) VALUES (?, ?, ?, ?, ?, ?, ?, 0)',
        variables: [
          Variable.withString('t1'),
          Variable.withString('students'),
          Variable.withString('s1'),
          Variable.withString(jsonEncode({
            'id': 's1',
            'name': 'احمد',
            '_op': 'update',
            '_operation_id': 'parked-op',
          })),
          Variable.withString('{}'),
          Variable.withInt(5),
          Variable.withInt(1),
        ],
      );
      final conflict =
          await db.customSelect('SELECT id FROM sync_conflicts').get();

      final engine = _engine(db, t);
      await engine.resolveConflictRetryLocal(
          (conflict.single.data['id'] as num).toInt());
      // Let the fire-and-forget sync settle.
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(await engine.deadLetters(), isEmpty,
          reason: 'no permanent parked badge after retry-local');
      final q = await _queue(db);
      final parked = q.where((r) => r['operation_id'] == 'parked-op').toList();
      expect(
        parked.isEmpty || parked.single['sync_status'] == 'done',
        isTrue,
        reason: 'parked row completed (and may already be purged '
            'as an old done row), never left dead_letter',
      );
    });

    test('discard releases blocked successors', () async {
      final db = _db();
      final t = _FakeTransport();
      await db.customInsert(
        'INSERT INTO sync_queue (operation_id, tenant_id, entity, '
        'entity_id, operation, payload_json, base_revision, created_at, '
        'sync_status, retry_count, next_retry_at) VALUES '
        "(?, 't1', 'students', 's1', 'update', '{}', 0, 1, "
        "'dead_letter', 0, NULL), "
        "(?, 't1', 'students', 's1', 'update', '{}', 0, 2, "
        "'pending', 0, 9999999999999)",
        variables: [
          Variable.withString('dead-op'),
          Variable.withString('next-op'),
        ],
      );

      await _engine(db, t).discardDeadLetter('dead-op');

      final q = await _queue(db);
      expect(q, hasLength(1));
      expect(q.single['operation_id'], 'next-op');
      expect(q.single['next_retry_at'], isNull,
          reason: 'successor unblocked by the discard decision');
    });
  });

  group('legacy / unknown entity quarantine', () {
    test('legacy op parks visibly; rest of queue still syncs', () async {
      final db = _db();
      final t = _FakeTransport();
      await _enqueue(db, entity: 'refunds', entityId: 'r1');
      await _enqueue(db, entity: 'widgets', entityId: 'w1');
      await _enqueue(db, entity: 'students', entityId: 's1');

      final engine = _engine(db, t);
      await engine.pushOnce();
      await engine.pushOnce(); // second cycle must not abort either

      final q = await _queue(db);
      final refund = q.firstWhere((r) => r['entity'] == 'refunds');
      expect(refund['sync_status'], 'dead_letter');
      expect('${refund['last_error']}', contains('پرانا ریکارڈ'));
      final widget = q.firstWhere((r) => r['entity'] == 'widgets');
      expect(widget['sync_status'], 'dead_letter');
      expect('${widget['last_error']}', contains('نامعلوم'));
      expect(
        q.firstWhere((r) => r['entity'] == 'students')['sync_status'],
        'done',
      );
      expect(
        t.applyCalls.map((c) => c['p_entity']),
        ['students'],
        reason: 'parked ops are never sent, never silently deleted',
      );
      expect(await engine.deadLetters(), hasLength(2));
    });
  });

  group('FK defer cap', () {
    test('dependent parks visibly after the defer budget', () async {
      final db = _db();
      final t = _FakeTransport();
      t.onApply = (params) async {
        if (params['p_entity'] == 'invoices') return null;
        return {'ok': false, 'reason': 'fk_parent_missing'};
      };
      await _enqueue(db, entity: 'invoices', entityId: 'inv1');
      await _enqueue(db,
          entity: 'payments',
          entityId: 'pay1',
          payload: {'id': 'pay1', 'tenant_id': 't1', 'invoice_id': 'inv1'});

      final engine = _engine(db, t);
      for (var i = 0; i < 21; i++) {
        await _makeDue(db);
        await engine.pushOnce();
      }

      final q = await _queue(db);
      final payment = q.firstWhere((r) => r['entity'] == 'payments');
      expect(payment['sync_status'], 'dead_letter',
          reason: 'deferral is capped, not silent forever');
      expect(payment['retry_count'], 0, reason: 'waiting burned no retry');
      expect('${payment['last_error']}', contains('منسلک ریکارڈ'));
    });
  });

  group('canteen stock resurrection', () {
    test('edit payload omits stock unless explicitly set', () {
      const item = CanteenItem(
        id: 'i1',
        tenantId: 't1',
        name: 'سموسہ',
        pricePaisa: 5000,
        stock: 10, // stale form value; server may hold less
      );
      final edit = item.toUpdateJson();
      expect(edit.containsKey('stock'), isFalse,
          reason: 'name/price edit must not overwrite server stock');
      expect(edit['name'], 'سموسہ');

      final explicit = item.toUpdateJson(includeStock: true);
      expect(explicit['stock'], 10);

      const fresh = CanteenItem(
          id: '', tenantId: 't1', name: 'چائے', pricePaisa: 3000, stock: 5);
      expect(fresh.toInsertJson()['stock'], 5,
          reason: 'new items still carry initial stock');
    });
  });
}
