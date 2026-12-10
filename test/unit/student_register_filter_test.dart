/// Admin register filtering + paging (REG-P3-065, REG-P2-042).
///
/// The class/status/search filter runs in SQL inside
/// [studentRegisterViewProvider] — filter in, page out — via
/// [IStudentRepository.searchStudentsPage]; the class chips come from
/// a SELECT DISTINCT ([getDistinctClassNames]), never from a loaded
/// roster. The search text the provider sees is the screen's debounced
/// (committed) value.
///
/// The fake repository below implements the REAL paging contract
/// against an in-memory list (same filter semantics as the SQL:
/// exact class, active/inactive via [Student.isActive],
/// case-insensitive substring on name / father name / roll number,
/// offset + limit + total), so the provider logic is exercised
/// without a database. The SQL itself is proven against real Drift
/// in `student_repository_paging_test.dart`.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/data/models/student.dart';
import 'package:madrasa_360/data/repositories/student_repository.dart';
import 'package:madrasa_360/providers/student_provider.dart';

const _students = [
  Student(
    id: 's1',
    tenantId: 't1',
    rollNo: '101',
    name: 'Ahmed Raza',
    fatherName: 'Muhammad Raza',
    darjaId: 'd1',
    darjaName: 'درجہ اولیٰ',
    classId: 'c1',
    className: 'درجہ اولیٰ',
    isActive: true,
  ),
  Student(
    id: 's2',
    tenantId: 't1',
    rollNo: '102',
    name: 'Bilal Ahmed',
    fatherName: 'Usman Ghani',
    darjaId: 'd1',
    darjaName: 'درجہ اولیٰ',
    classId: 'c1',
    className: 'درجہ اولیٰ',
    isActive: false,
  ),
  Student(
    id: 's3',
    tenantId: 't1',
    rollNo: '201',
    name: 'Hassan Ali',
    fatherName: 'Ahmed Ali',
    darjaId: 'd2',
    darjaName: 'درجہ ثانیہ',
    classId: 'c2',
    className: 'درجہ ثانیہ',
    isActive: true,
  ),
];

/// In-memory [IStudentRepository]: only the two register reads are
/// real; everything else is out of scope for this provider test.
class _FakeStudentRepository implements IStudentRepository {
  _FakeStudentRepository(this.students);

  final List<Student> students;

  /// Last searchStudentsPage call, for offset/limit assertions.
  ({
    String? className,
    String? status,
    String? query,
    int limit,
    int offset
  })? lastPageCall;

  @override
  Future<StudentPage> searchStudentsPage({
    required String tenantId,
    String? className,
    String? status,
    String? query,
    required int limit,
    required int offset,
  }) async {
    lastPageCall = (
      className: className,
      status: status,
      query: query,
      limit: limit,
      offset: offset,
    );
    var list = students.where((s) => s.tenantId == tenantId).toList();
    if (className != null) {
      list = list.where((s) => s.className == className).toList();
    }
    if (status == 'active') {
      list = list.where((s) => s.isActive).toList();
    } else if (status == 'inactive') {
      list = list.where((s) => !s.isActive).toList();
    }
    final q = (query ?? '').toLowerCase();
    if (q.isNotEmpty) {
      list = list.where((s) {
        return s.name.toLowerCase().contains(q) ||
            s.fatherName.toLowerCase().contains(q) ||
            s.rollNo.toLowerCase().contains(q);
      }).toList();
    }
    final total = list.length;
    final pageRows = list.skip(offset).take(limit).toList();
    return StudentPage(
      students: pageRows,
      total: total,
      offset: offset,
      limit: limit,
    );
  }

  @override
  Future<List<String>> getDistinctClassNames({required String tenantId}) async {
    final names = students
        .where((s) => s.tenantId == tenantId)
        .map((s) => s.className)
        .where((c) => c.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    return names;
  }

  @override
  Future<List<Student>> getAllStudents({required String tenantId}) =>
      throw UnimplementedError();

  @override
  Future<List<Student>> getAllStudentsIncludingInactive(
          {required String tenantId}) =>
      throw UnimplementedError();

  @override
  Future<List<Student>> getStudentsByClass(String classId,
          {required String tenantId}) =>
      throw UnimplementedError();

  @override
  Future<List<Student>> getStudentsByDarja(String darjaId,
          {required String tenantId}) =>
      throw UnimplementedError();

  @override
  Future<Student?> getStudentById(String id, {required String tenantId}) =>
      throw UnimplementedError();

  @override
  Future<Student> upsertStudent(Student student, {required String tenantId}) =>
      throw UnimplementedError();

  @override
  Future<void> deleteStudent(String id, {required String tenantId}) =>
      throw UnimplementedError();
}

Future<ProviderContainer> _container({
  List<Student> students = _students,
  _FakeStudentRepository? fake,
  String? tenantId = 't1',
}) async {
  fake ??= _FakeStudentRepository(students);
  final c = ProviderContainer(overrides: [
    if (tenantId != null) currentTenantIdProvider.overrideWithValue(tenantId),
    studentRepositoryProvider.overrideWithValue(fake),
  ]);
  addTearDown(c.dispose);
  return c;
}

Future<StudentRegisterView> _view(
  ProviderContainer c,
  StudentRegisterFilter filter,
) =>
    c.read(studentRegisterViewProvider(filter).future);

void main() {
  group('studentRegisterViewProvider (REG-P3-065, REG-P2-042)', () {
    test('no filter returns the whole roster + sorted class names', () async {
      final view = await _view(
        await _container(),
        const StudentRegisterFilter(),
      );

      expect(view.students.map((s) => s.id), ['s1', 's2', 's3']);
      expect(view.classNames, ['درجہ اولیٰ', 'درجہ ثانیہ']);
      expect(view.total, 3);
      expect(view.hasMore, isFalse);
    });

    test('class chip filters rows but keeps the full chip list', () async {
      final view = await _view(
        await _container(),
        const StudentRegisterFilter(className: 'درجہ ثانیہ'),
      );

      expect(view.students.map((s) => s.id), ['s3']);
      // The chip list must not collapse when a class is selected.
      expect(view.classNames, ['درجہ اولیٰ', 'درجہ ثانیہ']);
      expect(view.total, 1);
    });

    test('status chips split active / inactive', () async {
      final c = await _container();
      final active = await _view(
        c,
        const StudentRegisterFilter(status: 'active'),
      );
      expect(active.students.map((s) => s.id), ['s1', 's3']);

      final inactive = await _view(
        c,
        const StudentRegisterFilter(status: 'inactive'),
      );
      expect(inactive.students.map((s) => s.id), ['s2']);
    });

    test('search matches name, father name and roll number', () async {
      final c = await _container();

      // Name, case-insensitive — s3 matches via father name 'Ahmed Ali'.
      var view = await _view(
        c,
        const StudentRegisterFilter(query: 'AHMED'),
      );
      expect(view.students.map((s) => s.id), ['s1', 's2', 's3']);

      // Father name only.
      view = await _view(
        c,
        const StudentRegisterFilter(query: 'usman'),
      );
      expect(view.students.map((s) => s.id), ['s2']);

      // Roll number only.
      view = await _view(
        c,
        const StudentRegisterFilter(query: '201'),
      );
      expect(view.students.map((s) => s.id), ['s3']);
    });

    test('class + status + search compose', () async {
      final view = await _view(
        await _container(),
        const StudentRegisterFilter(
          className: 'درجہ اولیٰ',
          status: 'active',
          query: 'ahmed',
        ),
      );
      expect(view.students.map((s) => s.id), ['s1']);
    });

    test('empty roster yields an empty view', () async {
      final view = await _view(
        await _container(students: const []),
        const StudentRegisterFilter(),
      );
      expect(view.students, isEmpty);
      expect(view.classNames, isEmpty);
      expect(view.total, 0);
      expect(view.hasMore, isFalse);
    });

    test('no tenant yields an empty view without touching the repo', () async {
      final fake = _FakeStudentRepository(_students);
      final c = await _container(fake: fake, tenantId: null);
      final view = await _view(c, const StudentRegisterFilter());
      expect(view.students, isEmpty);
      expect(view.total, 0);
      expect(fake.lastPageCall, isNull);
    });

    test('page 1 requests offset = one page size, same filter', () async {
      final fake = _FakeStudentRepository(_students);
      final c = await _container(fake: fake);
      await _view(c, const StudentRegisterFilter(page: 1));

      expect(fake.lastPageCall?.offset, kStudentRegisterPageSize);
      expect(fake.lastPageCall?.limit, kStudentRegisterPageSize);
      expect(fake.lastPageCall?.className, isNull);
      expect(fake.lastPageCall?.status, isNull);
      expect(fake.lastPageCall?.query, isNull);
    });

    test('total + hasMore pass through across pages', () async {
      final many = List<Student>.generate(
        60,
        (i) => Student(
          id: 's$i',
          tenantId: 't1',
          rollNo: '${100 + i}',
          name: 'Student $i',
          fatherName: 'Father $i',
          darjaId: 'd1',
          darjaName: 'درجہ اولیٰ',
          classId: 'c1',
          className: 'درجہ اولیٰ',
          isActive: true,
        ),
      );
      final c = await _container(students: many);

      final first = await _view(c, const StudentRegisterFilter());
      expect(first.students, hasLength(kStudentRegisterPageSize));
      expect(first.total, 60);
      expect(first.hasMore, isTrue);

      final second = await _view(
        c,
        const StudentRegisterFilter(page: 1),
      );
      expect(second.students, hasLength(10));
      expect(second.total, 60);
      expect(second.hasMore, isFalse);
    });

    test('equal filters are equal (provider memoizes per filter value)', () {
      const a = StudentRegisterFilter(query: 'ahmed');
      const b = StudentRegisterFilter(query: 'ahmed');
      const c = StudentRegisterFilter(query: 'bilal');
      const d = StudentRegisterFilter(query: 'ahmed', page: 1);
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(c));
      expect(a, isNot(d));
    });
  });
}
