// REG-P2-035 — missing-RPC gate for the sync engine.
//
// What is under test:
//   * SupabaseSyncTransport.isMissingFunctionError — the pure classifier
//     that distinguishes PostgREST's "function does not exist" (HTTP 404 /
//     PGRST202, i.e. migration 050 not applied) from every other failure.
//   * SyncEngine push behaviour when the transport throws
//     SyncRpcMissingException: push pauses WITHOUT burning a retry, the
//     queue row stays `pending` with retry_count 0, the engine exposes
//     `serverOutdated` + emits SyncEvent.serverOutdated, a second push
//     makes no further RPC call, and clearing the flag resumes pushing.
//   * Contrast: a transient transport failure (null = timeout/offline)
//     still records a `failed` row with retry_count 1 and does NOT set
//     the flag — the gate fires only for a missing RPC, never for
//     ordinary outages.
//
// Runs against a REAL in-memory Drift database with an injected fake
// transport (same seam as test/unit/sync/offline_transitions_test.dart).
// The production transport's live `.rpc()` call is NOT exercised here —
// the classifier unit tests pin exactly what it looks for.

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/sync/sync_engine.dart';
import 'package:madrasa_360/data/local/app_database.dart' as adb;
import 'package:supabase_flutter/supabase_flutter.dart';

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

/// Minimal scriptable transport: only applyOp is configurable; pull
/// pages are empty, single-row fetch reports absence.
class _ScriptableTransport implements SyncTransport {
  final List<Map<String, Object?>> applyCalls = [];
  Future<Map<String, dynamic>?> Function(Map<String, Object?> params)? onApply;

  @override
  Future<Map<String, dynamic>?> applyOp(Map<String, Object?> params) async {
    applyCalls.add(params);
    if (onApply != null) return onApply!(params);
    return {'ok': true, 'new_revision': 1};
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

Future<void> _enqueueStudent(adb.AppDatabase db, String id) async {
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

void main() {
  group('isMissingFunctionError — missing-RPC classifier', () {
    test('PGRST202 code classifies as missing, regardless of message', () {
      expect(
        SupabaseSyncTransport.isMissingFunctionError(
          const PostgrestException(message: 'anything', code: 'PGRST202'),
        ),
        isTrue,
      );
    });

    test('missing-function message classifies as missing without a code', () {
      expect(
        SupabaseSyncTransport.isMissingFunctionError(
          const PostgrestException(
            message:
                'Could not find the function public.sync_apply_idempotent in the schema cache',
          ),
        ),
        isTrue,
      );
    });

    test('RLS denial (42501) is not a missing function', () {
      expect(
        SupabaseSyncTransport.isMissingFunctionError(
          const PostgrestException(message: 'permission denied', code: '42501'),
        ),
        isFalse,
      );
    });

    test('unrelated PostgREST error is not a missing function', () {
      expect(
        SupabaseSyncTransport.isMissingFunctionError(
          const PostgrestException(message: 'row not found', code: 'PGRST116'),
        ),
        isFalse,
      );
    });

    test('non-PostgREST errors are not missing functions', () {
      expect(SupabaseSyncTransport.isMissingFunctionError(Exception('boom')),
          isFalse);
      expect(SupabaseSyncTransport.isMissingFunctionError('boom'), isFalse);
    });
  });

  group('SyncEngine — missing RPC pauses push without burning retries', () {
    test('one 404 pauses push: row stays pending, retry_count 0, one call',
        () async {
      final db = _openTestDb();
      final transport = _ScriptableTransport()
        ..onApply = (_) async {
          throw const SyncRpcMissingException();
        };
      final engine = SyncEngine(
        db: db,
        tenantId: 't1',
        transport: transport,
        isOnlineOverride: () async => true,
      );
      await _enqueueStudent(db, 's1');

      final events = <SyncEvent>[];
      final sub = engine.events.listen(events.add);

      await engine.pushOnce();
      // Broadcast-stream delivery is asynchronous: yield so the
      // serverOutdated event reaches the listener before cancelling it.
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();

      // The gate fired: exactly one RPC attempt, no retry burn.
      expect(transport.applyCalls.length, 1);
      expect(engine.serverOutdated, isTrue);
      expect(events, contains(SyncEvent.serverOutdated));

      // The row is released back to pending, untouched — NOT failed,
      // NOT dead_letter, and its retry budget is intact.
      final q = await _queueRow(db, 's1');
      expect(q!['sync_status'], 'pending');
      expect((q['retry_count'] as num).toInt(), 0);
      expect(q['last_error'], isNull);
    });

    test('second push while flagged makes no further RPC call', () async {
      final db = _openTestDb();
      final transport = _ScriptableTransport()
        ..onApply = (_) async {
          throw const SyncRpcMissingException();
        };
      final engine = SyncEngine(
        db: db,
        tenantId: 't1',
        transport: transport,
        isOnlineOverride: () async => true,
      );
      await _enqueueStudent(db, 's1');

      await engine.pushOnce();
      expect(transport.applyCalls.length, 1);

      await engine.pushOnce();
      await engine.pushOnce();
      expect(transport.applyCalls.length, 1,
          reason: 'pushOnce must return early while serverOutdated');
      expect(engine.serverOutdated, isTrue);
      final q = await _queueRow(db, 's1');
      expect(q!['sync_status'], 'pending');
    });

    test('clearServerOutdated resumes push and the row drains', () async {
      final db = _openTestDb();
      final transport = _ScriptableTransport()
        ..onApply = (_) async {
          throw const SyncRpcMissingException();
        };
      final engine = SyncEngine(
        db: db,
        tenantId: 't1',
        transport: transport,
        isOnlineOverride: () async => true,
      );
      await _enqueueStudent(db, 's1');

      await engine.pushOnce();
      expect(engine.serverOutdated, isTrue);

      // Migration 050 applied: the RPC now succeeds. clearServerOutdated
      // triggers a sync (fire-and-forget); poll until the row drains.
      transport.onApply = (_) async => {'ok': true, 'new_revision': 1};
      engine.clearServerOutdated();
      expect(engine.serverOutdated, isFalse);

      Map<String, dynamic>? q;
      for (var i = 0; i < 100; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        q = await _queueRow(db, 's1');
        if (q!['sync_status'] == 'done') break;
      }
      expect(q!['sync_status'], 'done');
      // Exactly one more RPC call: the resumed push, same operation_id.
      expect(transport.applyCalls.length, 2);
      expect(transport.applyCalls[0]['p_operation_id'],
          transport.applyCalls[1]['p_operation_id']);
    });

    test('transient null (timeout) still burns a retry, no flag set', () async {
      final db = _openTestDb();
      final transport = _ScriptableTransport()
        ..onApply = (_) async => null; // timeout / went-offline
      final engine = SyncEngine(
        db: db,
        tenantId: 't1',
        transport: transport,
        isOnlineOverride: () async => true,
      );
      await _enqueueStudent(db, 's1');

      await engine.pushOnce();

      // Contrast with the missing-RPC case: ordinary transport failure
      // keeps the old behaviour — backoff, retry budget consumed.
      expect(engine.serverOutdated, isFalse);
      final q = await _queueRow(db, 's1');
      expect(q!['sync_status'], 'failed');
      expect((q['retry_count'] as num).toInt(), 1);
    });
  });
}
