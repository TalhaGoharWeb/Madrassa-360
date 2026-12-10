// Student management credibility fixes — unit tests.
//
// Implementation files under test:
//   lib/data/models/student.dart
//     (section/status fields, fromJson/toJson round-trip, copyWith
//      preserves all fields, statusLabel)
//   lib/data/repositories/student_repository.dart
//     (LocalStudentRepository: roll-number auto-assignment, duplicate
//      guard, darja→class resolution incl. default-class creation,
//      getStudentsByDarja, status transitions)
//
// What is real here:
//   * Every test executes against a REAL in-memory Drift database via
//     the actual repository code paths — no mocks, no fakes.
//   * SyncEngine is null (as when logged out): writes still land in the
//     envelope + sync_queue locally; the opportunistic sync trigger is
//     skipped. Queue rows are asserted to prove offline-first writes.
//   * Darja/class rows are written with the same SyncEngine.writeLocalRow
//     envelope helper the app uses.

import 'dart:convert';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/sync/sync_engine.dart';
import 'package:madrasa_360/data/local/app_database.dart' as adb;
import 'package:madrasa_360/data/models/student.dart';
import 'package:madrasa_360/data/repositories/student_repository.dart';
import 'package:uuid/uuid.dart';

const _tenant = 'tenant-test-001';
const _tenantB = 'tenant-test-002';

adb.AppDatabase _openTestDb() {
  final db = adb.AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  return db;
}

Future<String> _writeDarja(
    adb.AppDatabase db, String tenantId, String name) async {
  final id = const Uuid().v4();
  await SyncEngine.writeLocalRow(
    db,
    table: 'darjas',
    id: id,
    tenantId: tenantId,
    indexed: {'name': name},
    data: {'id': id, 'tenant_id': tenantId, 'name': name},
  );
  return id;
}

Future<String> _writeClass(
    adb.AppDatabase db, String tenantId, String darjaId, String name) async {
  final id = const Uuid().v4();
  await SyncEngine.writeLocalRow(
    db,
    table: 'classes',
    id: id,
    tenantId: tenantId,
    indexed: {'name': name, 'darja_id': darjaId},
    data: {
      'id': id,
      'tenant_id': tenantId,
      'darja_id': darjaId,
      'name': name,
      'is_active': true,
    },
  );
  return id;
}

Student _admission({
  required String tenantId,
  required String name,
  required String fatherName,
  required String darjaId,
  required String darjaName,
  String section = 'الف',
}) {
  return Student(
    id: const Uuid().v4(),
    tenantId: tenantId,
    rollNo: '',
    name: name,
    fatherName: fatherName,
    darjaId: darjaId,
    darjaName: darjaName,
    // The dialog binds darja rows, so classId carries the darja UUID —
    // the repository must resolve it to a real class row.
    classId: darjaId,
    className: darjaName,
    section: section,
  );
}

/// The queued sync payload for the latest op on [entityId].
/// The payload is what the server sees (sync_apply): the local row's
/// data JSON is NOT the contract — the queue is. [operation] narrows
/// to the latest create/update op when the entity has several queued.
Future<Map<String, dynamic>> _queuePayload(
  adb.AppDatabase db,
  String entityId, {
  String? operation,
}) async {
  final rows = await db.customSelect(
    'SELECT payload_json FROM sync_queue WHERE entity_id = ? '
    '${operation == null ? '' : "AND operation = ? "}'
    'ORDER BY rowid DESC LIMIT 1',
    variables: [
      Variable.withString(entityId),
      if (operation != null) Variable.withString(operation),
    ],
  ).get();
  expect(rows.length, 1, reason: 'expected a queued op for $entityId');
  return jsonDecode(rows.first.data['payload_json'] as String)
      as Map<String, dynamic>;
}

void main() {
  group('Student model — section/status', () {
    test('fromJson/toJson round-trips section and status', () {
      final s = Student(
        id: 's1',
        tenantId: _tenant,
        rollNo: '7',
        name: 'احمد',
        fatherName: 'محمد',
        darjaId: 'd1',
        darjaName: 'ناظرہ',
        classId: 'c1',
        className: 'ناظرہ (ب)',
        section: 'ب',
        status: Student.statusTransferred,
        isActive: false,
      );
      final rt = Student.fromJson({...s.toJson(), 'id': s.id});
      expect(rt.section, 'ب');
      expect(rt.status, Student.statusTransferred);
      expect(rt.isActive, isFalse);
      expect(rt.rollNo, '7');
    });

    test('statusLabel is Urdu for every lifecycle value', () {
      Student withStatus(String st) => Student(
            id: 's',
            tenantId: _tenant,
            rollNo: '1',
            name: 'ا',
            fatherName: 'ب',
            darjaId: '',
            darjaName: '',
            classId: '',
            className: '',
            status: st,
          );
      expect(withStatus('active').statusLabel, 'فعال');
      expect(withStatus('left').statusLabel, 'رخصت');
      expect(withStatus('transferred').statusLabel, 'منتقل');
      expect(withStatus('graduated').statusLabel, 'فارغ التحصیل');
    });

    test('fromJson tolerates missing roll_no/section/status (legacy rows)', () {
      final s = Student.fromJson({
        'id': 's1',
        'tenant_id': _tenant,
        'name': 'احمد',
        'father_name': 'محمد',
      });
      expect(s.rollNo, '');
      expect(s.section, '');
      expect(s.status, Student.statusActive);
      expect(s.isActive, isTrue);
    });
  });

  group('LocalStudentRepository — roll numbers', () {
    test('auto-assigns sequential tenant-scoped roll numbers', () async {
      final db = _openTestDb();
      final repo = LocalStudentRepository(db, null);
      final darja = await _writeDarja(db, _tenant, 'ناظرہ');
      await _writeClass(db, _tenant, darja, 'ناظرہ (الف)');

      final s1 = await repo.upsertStudent(
        _admission(
            tenantId: _tenant,
            name: 'احمد',
            fatherName: 'محمد',
            darjaId: darja,
            darjaName: 'ناظرہ'),
        tenantId: _tenant,
      );
      final s2 = await repo.upsertStudent(
        _admission(
            tenantId: _tenant,
            name: 'بلال',
            fatherName: 'کریم',
            darjaId: darja,
            darjaName: 'ناظرہ'),
        tenantId: _tenant,
      );
      expect(s1.rollNo, '1');
      expect(s2.rollNo, '2');
    });

    test('roll numbers are scoped per tenant', () async {
      final db = _openTestDb();
      final repo = LocalStudentRepository(db, null);
      final dA = await _writeDarja(db, _tenant, 'ناظرہ');
      final dB = await _writeDarja(db, _tenantB, 'ناظرہ');
      await _writeClass(db, _tenant, dA, 'ناظرہ (الف)');
      await _writeClass(db, _tenantB, dB, 'ناظرہ (الف)');

      final sA = await repo.upsertStudent(
        _admission(
            tenantId: _tenant,
            name: 'احمد',
            fatherName: 'محمد',
            darjaId: dA,
            darjaName: 'ناظرہ'),
        tenantId: _tenant,
      );
      final sB = await repo.upsertStudent(
        _admission(
            tenantId: _tenantB,
            name: 'احمد',
            fatherName: 'محمد',
            darjaId: dB,
            darjaName: 'ناظرہ'),
        tenantId: _tenantB,
      );
      expect(sA.rollNo, '1');
      expect(sB.rollNo, '1');
    });

    test('explicit roll numbers are preserved, not overwritten', () async {
      final db = _openTestDb();
      final repo = LocalStudentRepository(db, null);
      final darja = await _writeDarja(db, _tenant, 'ناظرہ');
      await _writeClass(db, _tenant, darja, 'ناظرہ (الف)');

      final base = _admission(
          tenantId: _tenant,
          name: 'احمد',
          fatherName: 'محمد',
          darjaId: darja,
          darjaName: 'ناظرہ');
      final saved = await repo.upsertStudent(
        base.copyWith(rollNo: '42'),
        tenantId: _tenant,
      );
      expect(saved.rollNo, '42');
    });
  });

  group(
      'LocalStudentRepository — server-side roll-number contract (REG-P2-036)',
      () {
    test(
        'auto-assigned admission queues a BLANK roll_no for the server to mint',
        () async {
      final db = _openTestDb();
      final repo = LocalStudentRepository(db, null);
      final darja = await _writeDarja(db, _tenant, 'ناظرہ');
      await _writeClass(db, _tenant, darja, 'ناظرہ (الف)');

      final saved = await repo.upsertStudent(
        _admission(
            tenantId: _tenant,
            name: 'احمد',
            fatherName: 'محمد',
            darjaId: darja,
            darjaName: 'ناظرہ'),
        tenantId: _tenant,
      );

      // Local row keeps the provisional number (display/sort before
      // the first sync); the server number overwrites it on pull.
      expect(saved.rollNo, '1');
      final reread = await repo.getStudentById(saved.id, tenantId: _tenant);
      expect(reread!.rollNo, '1');

      // But the queued CREATE defers to the server sequence
      // (migration 057 trigger mints on blank roll_no): two devices
      // admitting at once can never mint the same number, because
      // neither device mints at all.
      final payload = await _queuePayload(db, saved.id);
      expect(payload['roll_no'], '');
    });

    test('two auto admissions both defer to the server sequence', () async {
      final db = _openTestDb();
      final repo = LocalStudentRepository(db, null);
      final darja = await _writeDarja(db, _tenant, 'ناظرہ');
      await _writeClass(db, _tenant, darja, 'ناظرہ (الف)');

      final s1 = await repo.upsertStudent(
        _admission(
            tenantId: _tenant,
            name: 'احمد',
            fatherName: 'محمد',
            darjaId: darja,
            darjaName: 'ناظرہ'),
        tenantId: _tenant,
      );
      final s2 = await repo.upsertStudent(
        _admission(
            tenantId: _tenant,
            name: 'بلال',
            fatherName: 'کریم',
            darjaId: darja,
            darjaName: 'ناظرہ'),
        tenantId: _tenant,
      );

      // Provisional local numbers stay distinct (max+1), and BOTH
      // queued payloads are blank — the race is decided server-side
      // by the 057 sequence, not by these numbers. True concurrent
      // minting cannot be exercised in this harness (no server); the
      // live two-device proof is a staging step — see
      // test/db/10_student_roll_no_and_duplicates.sql.
      expect(s1.rollNo, '1');
      expect(s2.rollNo, '2');
      expect((await _queuePayload(db, s1.id))['roll_no'], '');
      expect((await _queuePayload(db, s2.id))['roll_no'], '');
    });

    test('explicit roll number is queued verbatim (server enforces it)',
        () async {
      final db = _openTestDb();
      final repo = LocalStudentRepository(db, null);
      final darja = await _writeDarja(db, _tenant, 'ناظرہ');
      await _writeClass(db, _tenant, darja, 'ناظرہ (الف)');

      final saved = await repo.upsertStudent(
        _admission(
                tenantId: _tenant,
                name: 'احمد',
                fatherName: 'محمد',
                darjaId: darja,
                darjaName: 'ناظرہ')
            .copyWith(rollNo: '42'),
        tenantId: _tenant,
      );
      expect(saved.rollNo, '42');
      // A typed number is the user's intent: it is sent as-is, and a
      // taken one comes back from sync_apply (057) as a visible
      // roll_no_taken conflict — never silently replaced.
      expect((await _queuePayload(db, saved.id))['roll_no'], '42');
    });

    test('update keeps the stored roll number in its payload', () async {
      final db = _openTestDb();
      final repo = LocalStudentRepository(db, null);
      final darja = await _writeDarja(db, _tenant, 'ناظرہ');
      await _writeClass(db, _tenant, darja, 'ناظرہ (الف)');

      final created = await repo.upsertStudent(
        _admission(
            tenantId: _tenant,
            name: 'احمد',
            fatherName: 'محمد',
            darjaId: darja,
            darjaName: 'ناظرہ'),
        tenantId: _tenant,
      );
      // Simulate the post-pull state: the server minted '9', which
      // overwrote the provisional '1' locally.
      final edited = await repo.upsertStudent(
        created.copyWith(rollNo: '9', name: 'احمد رضا'),
        tenantId: _tenant,
      );
      expect(edited.rollNo, '9');
      // The UPDATE payload must carry the stored number — the server
      // never renumbers an existing student.
      expect(
          (await _queuePayload(db, edited.id, operation: 'update'))['roll_no'],
          '9');
    });
  });

  group('LocalStudentRepository — section persistence', () {
    test('section survives save → read round-trip', () async {
      final db = _openTestDb();
      final repo = LocalStudentRepository(db, null);
      final darja = await _writeDarja(db, _tenant, 'ناظرہ');
      await _writeClass(db, _tenant, darja, 'ناظرہ (ب)');

      final saved = await repo.upsertStudent(
        _admission(
            tenantId: _tenant,
            name: 'احمد',
            fatherName: 'محمد',
            darjaId: darja,
            darjaName: 'ناظرہ',
            section: 'ب'),
        tenantId: _tenant,
      );
      expect(saved.section, 'ب');

      final reread = await repo.getStudentById(saved.id, tenantId: _tenant);
      expect(reread, isNotNull);
      expect(reread!.section, 'ب');
    });
  });

  group('LocalStudentRepository — edit preserves data', () {
    test('edit via copyWith keeps dateOfBirth/dateOfAdmit/parentUserId',
        () async {
      final db = _openTestDb();
      final repo = LocalStudentRepository(db, null);
      final darja = await _writeDarja(db, _tenant, 'ناظرہ');
      await _writeClass(db, _tenant, darja, 'ناظرہ (الف)');

      final created = await repo.upsertStudent(
        _admission(
                tenantId: _tenant,
                name: 'احمد',
                fatherName: 'محمد',
                darjaId: darja,
                darjaName: 'ناظرہ')
            .copyWith(
          dateOfBirth: '2015-03-02',
          dateOfAdmit: '2024-04-01',
          parentUserId: 'parent-1',
        ),
        tenantId: _tenant,
      );

      // Simulate the edit dialog: copyWith only the edited fields.
      final edited = await repo.upsertStudent(
        created.copyWith(name: 'احمد رضا'),
        tenantId: _tenant,
      );
      expect(edited.name, 'احمد رضا');
      expect(edited.dateOfBirth, '2015-03-02');
      expect(edited.dateOfAdmit, '2024-04-01');
      expect(edited.parentUserId, 'parent-1');

      final reread = await repo.getStudentById(created.id, tenantId: _tenant);
      expect(reread!.dateOfBirth, '2015-03-02');
    });
  });

  group('LocalStudentRepository — duplicate guard', () {
    test('same name + father + class is rejected with Urdu message', () async {
      final db = _openTestDb();
      final repo = LocalStudentRepository(db, null);
      final darja = await _writeDarja(db, _tenant, 'ناظرہ');
      await _writeClass(db, _tenant, darja, 'ناظرہ (الف)');

      await repo.upsertStudent(
        _admission(
            tenantId: _tenant,
            name: 'احمد',
            fatherName: 'محمد',
            darjaId: darja,
            darjaName: 'ناظرہ'),
        tenantId: _tenant,
      );

      expect(
        () => repo.upsertStudent(
          _admission(
              tenantId: _tenant,
              name: '  احمد ',
              fatherName: 'محمد',
              darjaId: darja,
              darjaName: 'ناظرہ'),
          tenantId: _tenant,
        ),
        throwsA(isA<DuplicateStudentException>().having(
          (e) => e.message,
          'message',
          contains('پہلے سے موجود'),
        )),
      );

      // Exactly one live student — the duplicate never landed.
      final all = await repo.getAllStudents(tenantId: _tenant);
      expect(all.length, 1);
    });

    test(
        'blank father name on both sides still collides (REG-P2-054 NULL-safe mirror)',
        () async {
      final db = _openTestDb();
      final repo = LocalStudentRepository(db, null);
      final darja = await _writeDarja(db, _tenant, 'ناظرہ');
      await _writeClass(db, _tenant, darja, 'ناظرہ (الف)');

      await repo.upsertStudent(
        _admission(
            tenantId: _tenant,
            name: 'احمد',
            fatherName: '',
            darjaId: darja,
            darjaName: 'ناظرہ'),
        tenantId: _tenant,
      );

      // Mirrors the 054 NULL-safe server index (COALESCE name /
      // father_name to ''): two admissions with no father name are
      // the same identity, not two distinct ones. The server index
      // is the cross-device backstop; this pins the local half.
      expect(
        () => repo.upsertStudent(
          _admission(
              tenantId: _tenant,
              name: 'احمد',
              fatherName: '',
              darjaId: darja,
              darjaName: 'ناظرہ'),
          tenantId: _tenant,
        ),
        throwsA(isA<DuplicateStudentException>()),
      );
      expect((await repo.getAllStudents(tenantId: _tenant)).length, 1);
    });

    test('same name but different father is allowed', () async {
      final db = _openTestDb();
      final repo = LocalStudentRepository(db, null);
      final darja = await _writeDarja(db, _tenant, 'ناظرہ');
      await _writeClass(db, _tenant, darja, 'ناظرہ (الف)');

      await repo.upsertStudent(
        _admission(
            tenantId: _tenant,
            name: 'احمد',
            fatherName: 'محمد',
            darjaId: darja,
            darjaName: 'ناظرہ'),
        tenantId: _tenant,
      );
      await repo.upsertStudent(
        _admission(
            tenantId: _tenant,
            name: 'احمد',
            fatherName: 'کریم',
            darjaId: darja,
            darjaName: 'ناظرہ'),
        tenantId: _tenant,
      );
      expect((await repo.getAllStudents(tenantId: _tenant)).length, 2);
    });

    test('re-admission after deactivation is allowed', () async {
      final db = _openTestDb();
      final repo = LocalStudentRepository(db, null);
      final darja = await _writeDarja(db, _tenant, 'ناظرہ');
      await _writeClass(db, _tenant, darja, 'ناظرہ (الف)');

      final s = await repo.upsertStudent(
        _admission(
            tenantId: _tenant,
            name: 'احمد',
            fatherName: 'محمد',
            darjaId: darja,
            darjaName: 'ناظرہ'),
        tenantId: _tenant,
      );
      await repo.upsertStudent(
        s.copyWith(isActive: false, status: Student.statusLeft),
        tenantId: _tenant,
      );
      // Guard is live-only: the same child may be re-admitted.
      await repo.upsertStudent(
        _admission(
            tenantId: _tenant,
            name: 'احمد',
            fatherName: 'محمد',
            darjaId: darja,
            darjaName: 'ناظرہ'),
        tenantId: _tenant,
      );
      expect(
          (await repo.getAllStudentsIncludingInactive(tenantId: _tenant))
              .length,
          2);
    });
  });

  group('LocalStudentRepository — darja/class resolution', () {
    test(
        'darja UUID resolves to the section-matching class; '
        'getStudentsByDarja returns rows', () async {
      final db = _openTestDb();
      final repo = LocalStudentRepository(db, null);
      final darja = await _writeDarja(db, _tenant, 'ناظرہ');
      final classA = await _writeClass(db, _tenant, darja, 'ناظرہ (الف)');
      await _writeClass(db, _tenant, darja, 'ناظرہ (ب)');

      final saved = await repo.upsertStudent(
        _admission(
            tenantId: _tenant,
            name: 'احمد',
            fatherName: 'محمد',
            darjaId: darja,
            darjaName: 'ناظرہ',
            section: 'الف'),
        tenantId: _tenant,
      );

      // Write model now matches the read model: a REAL class UUID.
      expect(saved.classId, classA);
      expect(saved.classId, isNot(darja));

      final byDarja = await repo.getStudentsByDarja(darja, tenantId: _tenant);
      expect(byDarja.length, 1);
      expect(byDarja.first.name, 'احمد');
      expect(byDarja.first.className, 'ناظرہ (الف)');
      expect(byDarja.first.darjaName, 'ناظرہ');

      final byClass = await repo.getStudentsByClass(classA, tenantId: _tenant);
      expect(byClass.length, 1);
    });

    test('darja with no classes gets a default section class created',
        () async {
      final db = _openTestDb();
      final repo = LocalStudentRepository(db, null);
      final darja = await _writeDarja(db, _tenant, 'حفظ');

      final saved = await repo.upsertStudent(
        _admission(
            tenantId: _tenant,
            name: 'احمد',
            fatherName: 'محمد',
            darjaId: darja,
            darjaName: 'حفظ',
            section: 'ب'),
        tenantId: _tenant,
      );

      expect(saved.classId, isNot(darja));
      final byDarja = await repo.getStudentsByDarja(darja, tenantId: _tenant);
      expect(byDarja.length, 1);
      expect(byDarja.first.className, 'حفظ (ب)');

      // The auto-created class was queued for sync.
      final queued = await db
          .customSelect(
            "SELECT * FROM sync_queue WHERE entity = 'classes' LIMIT 1",
          )
          .get();
      expect(queued.length, 1);
    });
  });

  group('LocalStudentRepository — status transitions', () {
    test('deactivate hides from live queries, shows in admin register',
        () async {
      final db = _openTestDb();
      final repo = LocalStudentRepository(db, null);
      final darja = await _writeDarja(db, _tenant, 'ناظرہ');
      await _writeClass(db, _tenant, darja, 'ناظرہ (الف)');

      final s = await repo.upsertStudent(
        _admission(
            tenantId: _tenant,
            name: 'احمد',
            fatherName: 'محمد',
            darjaId: darja,
            darjaName: 'ناظرہ'),
        tenantId: _tenant,
      );
      await repo.upsertStudent(
        s.copyWith(isActive: false, status: Student.statusTransferred),
        tenantId: _tenant,
      );

      expect(await repo.getAllStudents(tenantId: _tenant), isEmpty);
      final admin =
          await repo.getAllStudentsIncludingInactive(tenantId: _tenant);
      expect(admin.length, 1);
      expect(admin.first.status, Student.statusTransferred);
      expect(admin.first.statusLabel, 'منتقل');

      // Rosters stay clean: inactive students are not on the class list.
      final byClass =
          await repo.getStudentsByClass(admin.first.classId, tenantId: _tenant);
      expect(byClass, isEmpty);
    });

    test('reactivate restores the student to live queries', () async {
      final db = _openTestDb();
      final repo = LocalStudentRepository(db, null);
      final darja = await _writeDarja(db, _tenant, 'ناظرہ');
      await _writeClass(db, _tenant, darja, 'ناظرہ (الف)');

      final s = await repo.upsertStudent(
        _admission(
            tenantId: _tenant,
            name: 'احمد',
            fatherName: 'محمد',
            darjaId: darja,
            darjaName: 'ناظرہ'),
        tenantId: _tenant,
      );
      final off = await repo.upsertStudent(
        s.copyWith(isActive: false, status: Student.statusLeft),
        tenantId: _tenant,
      );
      await repo.upsertStudent(
        off.copyWith(isActive: true, status: Student.statusActive),
        tenantId: _tenant,
      );
      final live = await repo.getAllStudents(tenantId: _tenant);
      expect(live.length, 1);
      expect(live.first.statusLabel, 'فعال');
    });
  });

  group('LocalStudentRepository — sync queue', () {
    test('admission enqueues a create op with section/status payload',
        () async {
      final db = _openTestDb();
      final repo = LocalStudentRepository(db, null);
      final darja = await _writeDarja(db, _tenant, 'ناظرہ');
      await _writeClass(db, _tenant, darja, 'ناظرہ (الف)');

      final saved = await repo.upsertStudent(
        _admission(
            tenantId: _tenant,
            name: 'احمد',
            fatherName: 'محمد',
            darjaId: darja,
            darjaName: 'ناظرہ',
            section: 'الف'),
        tenantId: _tenant,
      );
      final rows = await db.customSelect(
        'SELECT * FROM sync_queue WHERE entity_id = ? LIMIT 1',
        variables: [Variable.withString(saved.id)],
      ).get();
      expect(rows.length, 1);
      expect(rows.first.data['operation'], 'create');
      expect(rows.first.data['entity'], 'students');
    });
  });
}
