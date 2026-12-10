/// Staff-repository unit tests (REG-P3-058).
///
/// Implementation file under test:
///   lib/data/repositories/staff_repository.dart
///     (LocalStaffRepository against a REAL in-memory Drift database)
///
/// What is real here:
///   * upsertStaff create: writes the local `staff` envelope row AND a
///     sync_queue `create` row in the same transaction (queue-first).
///   * upsertStaff update: a second upsert of the same id enqueues an
///     `update` (not a second `create`) with the bumped base revision.
///   * pendingUploadId is recorded in the queued payload as
///     `_pending_upload_id` (the sync engine's upload gate consumes it).
///   * deleteStaff soft-deletes locally (deleted_at set, row unreadable)
///     and enqueues a `delete` op.
///
/// What is NOT covered here (needs a live database / client seam):
///   * getStaff / getStaffById — remote reads through SupabaseService
///     with no injectable client; LocalStaffRepository has no
///     client-override seam (cf. LocalFeeRepository). Adding one is a
///     separate change; the writes above are the offline-first contract
///     that matters for queue correctness.

import 'dart:convert';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/sync/sync_engine.dart';
import 'package:madrasa_360/data/local/app_database.dart' as adb;
import 'package:madrasa_360/data/models/staff.dart';
import 'package:madrasa_360/data/repositories/staff_repository.dart';

adb.AppDatabase _openTestDb() {
  final db = adb.AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  return db;
}

LocalStaffRepository _repo(adb.AppDatabase db) =>
    LocalStaffRepository(db, null);

const _tenant = 't1';

Staff _staff({String id = 'st1', String name = 'احمد علی'}) => Staff(
      id: id,
      tenantId: _tenant,
      name: name,
      fatherName: 'محمد علی',
      designation: 'استاد',
      phone: '03001234567',
      joiningDate: '2026-01-01',
    );

Future<List<Map<String, dynamic>>> _queueRows(
  adb.AppDatabase db,
  String entityId,
) async {
  final rows = await db.customSelect(
    'SELECT operation, payload_json FROM sync_queue WHERE entity_id = ? '
    'ORDER BY created_at',
    variables: [Variable.withString(entityId)],
  ).get();
  return [
    for (final r in rows)
      {
        'operation': r.data['operation'],
        'payload': jsonDecode(r.data['payload_json'] as String)
            as Map<String, dynamic>,
      },
  ];
}

void main() {
  group('upsertStaff create (REG-P3-058)', () {
    test('writes the local envelope row and enqueues a create', () async {
      final db = _openTestDb();
      final repo = _repo(db);

      final saved = await repo.upsertStaff(_staff(), tenantId: _tenant);
      expect(saved.id, 'st1');

      final local = await LocalRows.byId(db, 'staff', _tenant, 'st1');
      expect(local, isNotNull);
      expect((local!['_data'] as Map)['name'], 'احمد علی');
      expect((local['_data'] as Map)['designation'], 'استاد');

      final queue = await _queueRows(db, 'st1');
      expect(queue, hasLength(1));
      expect(queue.single['operation'], 'create');
      final payload = queue.single['payload'] as Map<String, dynamic>;
      expect(payload['tenant_id'], _tenant);
      expect(payload['name'], 'احمد علی');
      expect(payload['_pending_upload_id'], isNull);
    });

    test('pendingUploadId is recorded in the queued payload', () async {
      final db = _openTestDb();
      final repo = _repo(db);

      await repo.upsertStaff(_staff(),
          tenantId: _tenant, pendingUploadId: 'upl-123');

      final queue = await _queueRows(db, 'st1');
      expect(queue, hasLength(1));
      final payload = queue.single['payload'] as Map<String, dynamic>;
      expect(payload['_pending_upload_id'], 'upl-123');
      // The envelope data JSON carries it too (the engine reads the
      // payload, but the row must agree).
      final local = await LocalRows.byId(db, 'staff', _tenant, 'st1');
      expect((local!['_data'] as Map)['_pending_upload_id'], 'upl-123');
    });
  });

  group('upsertStaff update (REG-P3-058)', () {
    test('second upsert enqueues update with the new values', () async {
      final db = _openTestDb();
      final repo = _repo(db);

      await repo.upsertStaff(_staff(), tenantId: _tenant);
      await repo.upsertStaff(_staff(name: 'احمد علی خان'), tenantId: _tenant);

      final local = await LocalRows.byId(db, 'staff', _tenant, 'st1');
      expect((local!['_data'] as Map)['name'], 'احمد علی خان');

      final queue = await _queueRows(db, 'st1');
      expect(queue, hasLength(2));
      expect(queue[0]['operation'], 'create');
      expect(queue[1]['operation'], 'update');
      expect(
        (queue[1]['payload'] as Map<String, dynamic>)['name'],
        'احمد علی خان',
      );
    });
  });

  group('deleteStaff (REG-P3-058)', () {
    test('soft-deletes locally and enqueues a delete op', () async {
      final db = _openTestDb();
      final repo = _repo(db);

      await repo.upsertStaff(_staff(), tenantId: _tenant);
      await repo.deleteStaff('st1', tenantId: _tenant);

      // Locally unreadable (deleted_at set).
      expect(await LocalRows.byId(db, 'staff', _tenant, 'st1'), isNull);
      // Raw row still exists, tombstoned.
      final raw = await db.customSelect(
        'SELECT deleted_at FROM staff WHERE id = ? AND tenant_id = ?',
        variables: [
          Variable.withString('st1'),
          Variable.withString(_tenant),
        ],
      ).get();
      expect(raw, hasLength(1));
      expect(raw.single.data['deleted_at'], isNotNull);

      final queue = await _queueRows(db, 'st1');
      expect(queue, hasLength(2));
      expect(queue.last['operation'], 'delete');
      expect(
        (queue.last['payload'] as Map<String, dynamic>)['id'],
        'st1',
      );
    });
  });
}
