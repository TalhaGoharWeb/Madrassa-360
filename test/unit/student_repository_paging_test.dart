/// Server-side student register paging (REG-P2-042).
///
/// [LocalStudentRepository.searchStudentsPage] must filter + page in
/// SQL (WHERE + LIMIT/OFFSET) over the local Drift store, and
/// [getDistinctClassNames] must supply the class chips without a
/// loaded roster.
///
/// What is real here: every test executes against a REAL in-memory
/// Drift database via the actual repository code paths — no mocks,
/// no fakes (same style as `student_management_test.dart`).
/// SyncEngine is null (as when logged out).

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
  bool isActive = true,
  String status = Student.statusActive,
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
    // the repository resolves it to a real class row by section.
    classId: darjaId,
    className: darjaName,
    section: section,
    status: status,
    isActive: isActive,
  );
}

/// Seeded store: 7 students, roll numbers 1–7 in admission order.
/// Class A 'ناظرہ (الف)': s1, s2 active, s3 inactive.
/// Class B 'ناظرہ (ب)': s4, s5, s7 active, s6 inactive.
class _Seed {
  _Seed(this.db, this.repo, this.ids);

  final adb.AppDatabase db;
  final LocalStudentRepository repo;

  /// 's1'..'s7' -> student id.
  final Map<String, String> ids;
}

Future<_Seed> _seeded() async {
  final db = _openTestDb();
  final repo = LocalStudentRepository(db, null);
  final darja = await _writeDarja(db, _tenant, 'ناظرہ');
  await _writeClass(db, _tenant, darja, 'ناظرہ (الف)');
  await _writeClass(db, _tenant, darja, 'ناظرہ (ب)');

  Future<String> admit(
    String name,
    String fatherName,
    String section, {
    bool isActive = true,
  }) async {
    final saved = await repo.upsertStudent(
      _admission(
        tenantId: _tenant,
        name: name,
        fatherName: fatherName,
        darjaId: darja,
        darjaName: 'ناظرہ',
        section: section,
        isActive: isActive,
        status: isActive ? Student.statusActive : Student.statusLeft,
      ),
      tenantId: _tenant,
    );
    return saved.id;
  }

  final ids = <String, String>{
    's1': await admit('Ahmed Raza', 'Muhammad Raza', 'الف'),
    's2': await admit('Bilal Ahmed', 'Usman Ghani', 'الف'),
    's3': await admit('Usman Tariq', 'Kareem Bakhsh', 'الف', isActive: false),
    's4': await admit('Hassan Ali', 'Ahmed Ali', 'ب'),
    's5': await admit('Zaid Akbar', 'Hassan Raza', 'ب'),
    's6': await admit('Omar Farooq', 'Tariq Aziz', 'ب', isActive: false),
    's7': await admit('Talha Yousuf', 'Bilal Hussain', 'ب'),
  };
  return _Seed(db, repo, ids);
}

void main() {
  group('searchStudentsPage (REG-P2-042)', () {
    test('pages through the roster with total + hasMore', () async {
      final seed = await _seeded();

      final p0 = await seed.repo.searchStudentsPage(
        tenantId: _tenant,
        limit: 3,
        offset: 0,
      );
      expect(p0.students.map((s) => s.id),
          [seed.ids['s1'], seed.ids['s2'], seed.ids['s3']]);
      expect(p0.total, 7);
      expect(p0.hasMore, isTrue);

      final p1 = await seed.repo.searchStudentsPage(
        tenantId: _tenant,
        limit: 3,
        offset: 3,
      );
      expect(p1.students.map((s) => s.id),
          [seed.ids['s4'], seed.ids['s5'], seed.ids['s6']]);
      expect(p1.total, 7);
      expect(p1.hasMore, isTrue);

      final p2 = await seed.repo.searchStudentsPage(
        tenantId: _tenant,
        limit: 3,
        offset: 6,
      );
      expect(p2.students.map((s) => s.id), [seed.ids['s7']]);
      expect(p2.total, 7);
      expect(p2.hasMore, isFalse);

      final pastEnd = await seed.repo.searchStudentsPage(
        tenantId: _tenant,
        limit: 3,
        offset: 7,
      );
      expect(pastEnd.students, isEmpty);
      expect(pastEnd.total, 7);
      expect(pastEnd.hasMore, isFalse);
    });

    test('className filter narrows rows and total', () async {
      final seed = await _seeded();

      final page = await seed.repo.searchStudentsPage(
        tenantId: _tenant,
        className: 'ناظرہ (ب)',
        limit: 50,
        offset: 0,
      );
      expect(page.students.map((s) => s.id), [
        seed.ids['s4'],
        seed.ids['s5'],
        seed.ids['s6'],
        seed.ids['s7'],
      ]);
      expect(page.total, 4);
      expect(page.hasMore, isFalse);
    });

    test('status splits active / inactive', () async {
      final seed = await _seeded();

      final active = await seed.repo.searchStudentsPage(
        tenantId: _tenant,
        status: 'active',
        limit: 50,
        offset: 0,
      );
      expect(active.students.map((s) => s.id), [
        seed.ids['s1'],
        seed.ids['s2'],
        seed.ids['s4'],
        seed.ids['s5'],
        seed.ids['s7'],
      ]);
      expect(active.total, 5);

      final inactive = await seed.repo.searchStudentsPage(
        tenantId: _tenant,
        status: 'inactive',
        limit: 50,
        offset: 0,
      );
      expect(
          inactive.students.map((s) => s.id), [seed.ids['s3'], seed.ids['s6']]);
      expect(inactive.total, 2);
    });

    test('query matches name, father name and roll number', () async {
      final seed = await _seeded();

      // Name, case-insensitive — s4 matches via father name 'Ahmed Ali'.
      var page = await seed.repo.searchStudentsPage(
        tenantId: _tenant,
        query: 'AHMED',
        limit: 50,
        offset: 0,
      );
      expect(page.students.map((s) => s.id),
          [seed.ids['s1'], seed.ids['s2'], seed.ids['s4']]);
      expect(page.total, 3);

      // Father name only + name ('Usman' is s3's name, s2's father).
      page = await seed.repo.searchStudentsPage(
        tenantId: _tenant,
        query: 'usman',
        limit: 50,
        offset: 0,
      );
      expect(page.students.map((s) => s.id), [seed.ids['s2'], seed.ids['s3']]);

      // Roll number only.
      page = await seed.repo.searchStudentsPage(
        tenantId: _tenant,
        query: '4',
        limit: 50,
        offset: 0,
      );
      expect(page.students.map((s) => s.id), [seed.ids['s4']]);

      // No match at all.
      page = await seed.repo.searchStudentsPage(
        tenantId: _tenant,
        query: 'zzz-no-such-student',
        limit: 50,
        offset: 0,
      );
      expect(page.students, isEmpty);
      expect(page.total, 0);
      expect(page.hasMore, isFalse);
    });

    test('LIKE wildcards in the query are literal, not patterns', () async {
      final seed = await _seeded();

      for (final wild in ['%', '_', '%_%']) {
        final page = await seed.repo.searchStudentsPage(
          tenantId: _tenant,
          query: wild,
          limit: 50,
          offset: 0,
        );
        expect(page.students, isEmpty,
            reason: 'query "$wild" must match nothing');
        expect(page.total, 0);
      }
    });

    test('class + status + query compose', () async {
      final seed = await _seeded();

      final page = await seed.repo.searchStudentsPage(
        tenantId: _tenant,
        className: 'ناظرہ (ب)',
        status: 'active',
        query: 'ali',
        limit: 50,
        offset: 0,
      );
      // Only s4: 'Hassan Ali' — s5's father is 'Hassan Raza'.
      expect(page.students.map((s) => s.id), [seed.ids['s4']]);
      expect(page.total, 1);
    });

    test('other tenants are excluded from pages and total', () async {
      final seed = await _seeded();
      final darjaB = await _writeDarja(seed.db, _tenantB, 'ناظرہ');
      await _writeClass(seed.db, _tenantB, darjaB, 'ناظرہ (الف)');
      await seed.repo.upsertStudent(
        _admission(
          tenantId: _tenantB,
          name: 'Ahmed Raza',
          fatherName: 'Muhammad Raza',
          darjaId: darjaB,
          darjaName: 'ناظرہ',
        ),
        tenantId: _tenantB,
      );

      final page = await seed.repo.searchStudentsPage(
        tenantId: _tenant,
        limit: 50,
        offset: 0,
      );
      expect(page.total, 7);
      expect(page.students.map((s) => s.tenantId).toSet(), {_tenant});
    });

    test('deleted students are excluded from pages and total', () async {
      final seed = await _seeded();
      await seed.repo.deleteStudent(seed.ids['s1']!, tenantId: _tenant);

      final page = await seed.repo.searchStudentsPage(
        tenantId: _tenant,
        limit: 50,
        offset: 0,
      );
      expect(page.total, 6);
      expect(page.students.map((s) => s.id), isNot(contains(seed.ids['s1'])));
    });

    test('limit / offset validation', () async {
      final seed = await _seeded();

      await expectLater(
        seed.repo.searchStudentsPage(tenantId: _tenant, limit: 0, offset: 0),
        throwsArgumentError,
      );
      await expectLater(
        seed.repo.searchStudentsPage(tenantId: _tenant, limit: 10, offset: -1),
        throwsArgumentError,
      );
    });

    test('empty tenant yields an empty page', () async {
      final seed = await _seeded();
      final page = await seed.repo.searchStudentsPage(
        tenantId: 'tenant-with-nobody',
        limit: 50,
        offset: 0,
      );
      expect(page.students, isEmpty);
      expect(page.total, 0);
      expect(page.hasMore, isFalse);
    });
  });

  group('getDistinctClassNames (REG-P2-042)', () {
    test('sorted, includes inactive students\' classes', () async {
      final seed = await _seeded();
      expect(
        await seed.repo.getDistinctClassNames(tenantId: _tenant),
        ['ناظرہ (الف)', 'ناظرہ (ب)'],
      );
    });

    test('excludes other tenants and classes left by deletion', () async {
      final seed = await _seeded();
      final darjaB = await _writeDarja(seed.db, _tenantB, 'ناظرہ');
      await _writeClass(seed.db, _tenantB, darjaB, 'دوسری جماعت');
      await seed.repo.upsertStudent(
        _admission(
          tenantId: _tenantB,
          name: 'Zaid',
          fatherName: 'Omar',
          darjaId: darjaB,
          darjaName: 'ناظرہ',
        ),
        tenantId: _tenantB,
      );

      expect(
        await seed.repo.getDistinctClassNames(tenantId: _tenant),
        ['ناظرہ (الف)', 'ناظرہ (ب)'],
      );

      // Deleting every student of class A drops it from the chips.
      await seed.repo.deleteStudent(seed.ids['s1']!, tenantId: _tenant);
      await seed.repo.deleteStudent(seed.ids['s2']!, tenantId: _tenant);
      await seed.repo.deleteStudent(seed.ids['s3']!, tenantId: _tenant);
      expect(
        await seed.repo.getDistinctClassNames(tenantId: _tenant),
        ['ناظرہ (ب)'],
      );
    });

    test('empty tenant yields no class names', () async {
      final seed = await _seeded();
      expect(
        await seed.repo.getDistinctClassNames(tenantId: 'tenant-with-nobody'),
        isEmpty,
      );
    });
  });
}
