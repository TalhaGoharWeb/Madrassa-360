// Wave D sync regressions (deep audit 2026-12-13, Area 5 H3–H5):
//
//   * SYNC-H3 — push orders entities parents-first (FK dependency
//     rank); an fk_parent_missing outcome defers the dependent
//     WITHOUT burning a retry while its parent is still queued, and
//     burns honestly when no queued parent explains it.
//   * SYNC-H4 — one unappliable pull row is quarantined (recorded,
//     counted) and the entity keeps pulling; staff/library/finance
//     entities pull now.
//   * SYNC-H5 — pull merge preserves local-only fields (071/074
//     version skew) and a stale pulled revision never overwrites a
//     newer local envelope.

import 'dart:convert';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/sync/sync_engine.dart';
import 'package:madrasa_360/data/local/app_database.dart' as adb;
import 'package:supabase_flutter/supabase_flutter.dart';

class _FakeTransport implements SyncTransport {
  final List<Map<String, Object?>> applyCalls = [];
  Future<Map<String, dynamic>?> Function(Map<String, Object?>)? onApply;

  /// Live rows per server table; served respecting afterVersion.
  final Map<String, List<Map<String, dynamic>>> liveRows = {};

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
  }) async {
    final rows = (liveRows[table] ?? const [])
        .where(
          (r) => ((r['server_version'] as num?)?.toInt() ?? 0) > afterVersion,
        )
        .toList()
      ..sort(
        (a, b) => ((a['server_version'] as num?)?.toInt() ?? 0).compareTo(
          (b['server_version'] as num?)?.toInt() ?? 0,
        ),
      );
    return rows.take(limit).toList();
  }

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

Future<Map<String, dynamic>> _queueRow(
  adb.AppDatabase db,
  String entityId,
) async {
  final rows = await db.customSelect(
    'SELECT * FROM sync_queue WHERE entity_id = ?',
    variables: [Variable.withString(entityId)],
  ).get();
  return rows.single.data;
}

void main() {
  group('SYNC-H3 FK ordering + defer', () {
    test('entities order parents-first regardless of queue age', () {
      expect(
        orderEntitiesByDependency([
          'payments',
          'results',
          'students',
          'invoices',
          'classes',
        ]),
        ['classes', 'students', 'invoices', 'payments', 'results'],
      );
      expect(isFkParentMissingReason('fk_parent_missing'), isTrue);
      expect(isFkParentMissingReason('conflict'), isFalse);
      expect(
        SupabaseSyncTransport.isForeignKeyError(
          const PostgrestException(
            message:
                'insert or update on table "payments" violates foreign key constraint',
            code: '23503',
          ),
        ),
        isTrue,
      );
    });

    test(
      'dependent defers without burning retry while parent queued',
      () async {
        final db = _db();
        final t = _FakeTransport();
        // Invoice (parent) fails transport; payment FK-fails.
        t.onApply = (params) async {
          if (params['p_entity'] == 'invoices') return null;
          return {'ok': false, 'reason': 'fk_parent_missing'};
        };
        // Enqueue the PAYMENT first (oldest) — ordering must still
        // push the invoice first.
        await SyncQueue.enqueue(
          db,
          tenantId: 't1',
          entity: 'payments',
          entityId: 'pay1',
          operation: 'create',
          payload: {
            'id': 'pay1',
            'tenant_id': 't1',
            'invoice_id': 'inv1',
            'student_id': 's1',
          },
          baseRevision: 0,
        );
        await SyncQueue.enqueue(
          db,
          tenantId: 't1',
          entity: 'invoices',
          entityId: 'inv1',
          operation: 'create',
          payload: {'id': 'inv1', 'tenant_id': 't1', 'student_id': 's1'},
          baseRevision: 0,
        );

        await _engine(db, t).pushOnce();

        expect(
          t.applyCalls.first['p_entity'],
          'invoices',
          reason: 'parent pushes first despite younger queue row',
        );
        final payment = await _queueRow(db, 'pay1');
        expect(
          payment['sync_status'],
          'pending',
          reason: 'deferred, not failed',
        );
        expect(payment['retry_count'], 0, reason: 'no retry burned');
        expect('${payment['last_error']}', contains('waiting for parent'));
        final invoice = await _queueRow(db, 'inv1');
        expect(
          invoice['retry_count'],
          1,
          reason: 'the parent itself burns its own retry honestly',
        );
      },
    );

    test('FK failure with no queued parent burns a retry', () async {
      final db = _db();
      final t = _FakeTransport();
      t.onApply = (_) async => {'ok': false, 'reason': 'fk_parent_missing'};
      await SyncQueue.enqueue(
        db,
        tenantId: 't1',
        entity: 'payments',
        entityId: 'pay1',
        operation: 'create',
        payload: {'id': 'pay1', 'tenant_id': 't1', 'invoice_id': 'inv-missing'},
        baseRevision: 0,
      );

      await _engine(db, t).pushOnce();

      final payment = await _queueRow(db, 'pay1');
      expect(payment['sync_status'], 'failed');
      expect(payment['retry_count'], 1);
    });
  });

  group('SYNC-H4 pull quarantine + coverage', () {
    test('one bad row quarantines; entity keeps pulling', () async {
      final db = _db();
      final t = _FakeTransport();
      t.liveRows['students'] = [
        {
          'id': 'bad1',
          'tenant_id': 't1',
          'name': null, // NOT NULL indexed column → unappliable
          'revision': 1,
          'server_version': 10,
          'updated_at': '2026-12-13T10:00:00Z',
        },
        {
          'id': 'good1',
          'tenant_id': 't1',
          'name': 'احمد',
          'revision': 1,
          'server_version': 11,
          'updated_at': '2026-12-13T10:00:00Z',
        },
      ];
      final engine = _engine(db, t);
      await engine.pullOnce();

      final good = await LocalRows.byId(db, 'students', 't1', 'good1');
      expect(good, isNotNull, reason: 'row after the bad one applied');
      expect(await engine.pullQuarantineCount(), 1);

      final wm = await db
          .customSelect(
            'SELECT last_server_version FROM sync_state '
            "WHERE entity = 'students' AND tenant_id = 't1'",
          )
          .get();
      expect(
        wm.single.data['last_server_version'],
        11,
        reason: 'watermark advanced past the poison row',
      );

      // Second pull: nothing re-processed, quarantine stable.
      await engine.pullOnce();
      expect(await engine.pullQuarantineCount(), 1);
    });

    test(
      'staff entity pulls into its envelope (was write-cache only)',
      () async {
        final db = _db();
        final t = _FakeTransport();
        t.liveRows['staff'] = [
          {
            'id': 'st1',
            'tenant_id': 't1',
            'name': 'استاد صاحب',
            'designation': 'مدرس',
            'revision': 2,
            'server_version': 5,
            'updated_at': '2026-12-13T10:00:00Z',
          },
        ];
        await _engine(db, t).pullOnce();
        final row = await LocalRows.byId(db, 'staff', 't1', 'st1');
        expect(row, isNotNull);
        expect(row!['name'], 'استاد صاحب');
        expect(row['server_revision'], 2);
      },
    );
  });

  group('SYNC-H5 pull merge + stale guard', () {
    test('mergePulledRow preserves local-only keys, server wins shared', () {
      final merged = mergePulledRow(
        localData: {
          'id': 's1',
          'name': 'Old',
          'father_cnic': '35202-1234567-1',
          'custom_values': {'x': 1},
          'phone': '0300',
        },
        serverRow: {'id': 's1', 'name': 'New', 'phone': null},
      );
      expect(merged['name'], 'New');
      expect(
        merged['phone'],
        isNull,
        reason: 'explicit server null clears the field',
      );
      expect(
        merged['father_cnic'],
        '35202-1234567-1',
        reason: '071 field absent server-side survives',
      );
      expect(merged['custom_values'], {'x': 1});
    });

    test(
      'pull preserves 071/074 local fields; stale revision skipped',
      () async {
        final db = _db();
        final t = _FakeTransport();
        // Local envelope from a newer app: server_revision 5, carries
        // admission + custom fields the (older) server row lacks.
        await db.customInsert(
          'INSERT INTO students (id, tenant_id, name, revision, '
          'server_revision, updated_at, data) VALUES (?, ?, ?, ?, ?, ?, ?)',
          variables: [
            Variable.withString('s1'),
            Variable.withString('t1'),
            Variable.withString('احمد'),
            Variable.withInt(3),
            Variable.withInt(5),
            Variable.withInt(0),
            Variable.withString(
              jsonEncode({
                'id': 's1',
                'tenant_id': 't1',
                'name': 'احمد',
                'father_cnic': '35202-1234567-1',
                'custom_values': {'blood': 'B+'},
              }),
            ),
          ],
        );
        t.liveRows['students'] = [
          {
            'id': 's1',
            'tenant_id': 't1',
            'name': 'احمد رضا',
            'revision': 6,
            'server_version': 20,
            'updated_at': '2026-12-13T10:00:00Z',
          },
        ];
        final engine = _engine(db, t);
        await engine.pullOnce();

        var row = await LocalRows.byId(db, 'students', 't1', 's1');
        final data = row!['_data'] as Map<String, dynamic>;
        expect(data['name'], 'احمد رضا');
        expect(
          data['father_cnic'],
          '35202-1234567-1',
          reason: 'local-only 071 field preserved across pull',
        );
        expect(data['custom_values'], {'blood': 'B+'});

        // A stale replay (older revision, higher watermark) must not
        // overwrite the newer envelope.
        t.liveRows['students'] = [
          {
            'id': 's1',
            'tenant_id': 't1',
            'name': 'پرانا نام',
            'revision': 4,
            'server_version': 21,
            'updated_at': '2026-12-12T10:00:00Z',
          },
        ];
        await engine.pullOnce();
        row = await LocalRows.byId(db, 'students', 't1', 's1');
        expect(
          (row!['_data'] as Map)['name'],
          'احمد رضا',
          reason: 'stale pulled revision skipped',
        );
        expect(row['server_revision'], 6);
      },
    );
  });
}
