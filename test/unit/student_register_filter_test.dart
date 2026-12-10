/// Admin register filtering (REG-P3-065): the class/status/search
/// filter runs in [studentRegisterViewProvider] — once per filter or
/// roster change — never in a widget `build`. The search text the
/// provider sees is the screen's debounced (committed) value.
///
/// NOTE (REG-P2-042, still open): this covers the filter itself, not
/// the roster load — the roster still arrives whole via
/// [allStudentsAdminProvider]. True server-side filtering needs a paged
/// repository query in `student_repository.dart` (outside this wave's
/// file scope); the filter object here is already shaped for it
/// (filter in, page out).

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/data/models/student.dart';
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

Future<ProviderContainer> _container(
    {List<Student> students = _students}) async {
  final c = ProviderContainer(overrides: [
    allStudentsAdminProvider.overrideWith((ref) async => students),
  ]);
  addTearDown(c.dispose);
  // Let the overridden FutureProvider complete before any view read.
  await c.read(allStudentsAdminProvider.future);
  return c;
}

void main() {
  group('studentRegisterViewProvider (REG-P3-065)', () {
    test('no filter returns the whole roster + sorted class names', () async {
      final view = (await _container())
          .read(studentRegisterViewProvider(const StudentRegisterFilter()));

      expect(view.students.map((s) => s.id), ['s1', 's2', 's3']);
      expect(view.classNames, ['درجہ اولیٰ', 'درجہ ثانیہ']);
    });

    test('class chip filters rows but keeps the full chip list', () async {
      final view = (await _container()).read(studentRegisterViewProvider(
        const StudentRegisterFilter(className: 'درجہ ثانیہ'),
      ));

      expect(view.students.map((s) => s.id), ['s3']);
      // The chip list must not collapse when a class is selected.
      expect(view.classNames, ['درجہ اولیٰ', 'درجہ ثانیہ']);
    });

    test('status chips split active / inactive', () async {
      final c = await _container();
      final active = c.read(studentRegisterViewProvider(
        const StudentRegisterFilter(status: 'active'),
      ));
      expect(active.students.map((s) => s.id), ['s1', 's3']);

      final inactive = c.read(studentRegisterViewProvider(
        const StudentRegisterFilter(status: 'inactive'),
      ));
      expect(inactive.students.map((s) => s.id), ['s2']);
    });

    test('search matches name, father name and roll number', () async {
      final c = await _container();

      // Name, case-insensitive — s3 matches via father name 'Ahmed Ali'.
      var view = c.read(studentRegisterViewProvider(
        const StudentRegisterFilter(query: 'AHMED'),
      ));
      expect(view.students.map((s) => s.id), ['s1', 's2', 's3']);

      // Father name only.
      view = c.read(studentRegisterViewProvider(
        const StudentRegisterFilter(query: 'usman'),
      ));
      expect(view.students.map((s) => s.id), ['s2']);

      // Roll number only.
      view = c.read(studentRegisterViewProvider(
        const StudentRegisterFilter(query: '201'),
      ));
      expect(view.students.map((s) => s.id), ['s3']);
    });

    test('class + status + search compose', () async {
      final view = (await _container()).read(studentRegisterViewProvider(
        const StudentRegisterFilter(
          className: 'درجہ اولیٰ',
          status: 'active',
          query: 'ahmed',
        ),
      ));
      expect(view.students.map((s) => s.id), ['s1']);
    });

    test('empty roster yields an empty view', () async {
      final view = (await _container(students: const [])).read(
        studentRegisterViewProvider(const StudentRegisterFilter()),
      );
      expect(view.students, isEmpty);
      expect(view.classNames, isEmpty);
    });

    test('equal filters are equal (provider memoizes per filter value)', () {
      const a = StudentRegisterFilter(query: 'ahmed');
      const b = StudentRegisterFilter(query: 'ahmed');
      const c = StudentRegisterFilter(query: 'bilal');
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(c));
    });
  });
}
