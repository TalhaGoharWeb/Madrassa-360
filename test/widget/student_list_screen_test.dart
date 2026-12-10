/// Admin register screen: search debounce (REG-P3-065) + server-side
/// paging (REG-P2-042).
///
/// Typing in the search field must NOT refilter per keystroke: the full
/// list stays visible until 300 ms after the last keystroke, then the
/// committed query filters. Class chips still filter immediately
/// (no debounce on chips). The pager fetches one server page at a
/// time (50 rows) — «اگلا» advances, «پچھلا» goes back, «اگلا» is
/// disabled on the last page.
///
/// The register view provider is overridden with a local in-memory
/// implementation of the same filter + paging contract, so the screen
/// behaviour is exercised without a database. The real provider logic
/// is covered in `test/unit/student_register_filter_test.dart`; the
/// SQL is covered in `test/unit/student_repository_paging_test.dart`.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/data/models/fee.dart';
import 'package:madrasa_360/data/models/student.dart';
import 'package:madrasa_360/presentation/screens/admin/student_list_screen.dart';
import 'package:madrasa_360/presentation/shell/shell_nav.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/fee_provider.dart';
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

/// In-memory register view: the same filter + paging contract as
/// [studentRegisterViewProvider] (filter in, page out), over [students].
StudentRegisterView _viewFor(
  List<Student> students,
  StudentRegisterFilter filter,
) {
  var list = students;
  if (filter.className != 'all') {
    list = list.where((s) => s.className == filter.className).toList();
  }
  if (filter.status == 'active') {
    list = list.where((s) => s.isActive).toList();
  } else if (filter.status == 'inactive') {
    list = list.where((s) => !s.isActive).toList();
  }
  final q = filter.query.toLowerCase();
  if (q.isNotEmpty) {
    list = list.where((s) {
      return s.name.toLowerCase().contains(q) ||
          s.fatherName.toLowerCase().contains(q) ||
          s.rollNo.toLowerCase().contains(q);
    }).toList();
  }
  final total = list.length;
  final pageRows = list
      .skip(filter.page * kStudentRegisterPageSize)
      .take(kStudentRegisterPageSize)
      .toList();
  final classNames = students
      .map((s) => s.className)
      .where((c) => c.isNotEmpty)
      .toSet()
      .toList()
    ..sort();
  return StudentRegisterView(
    students: pageRows,
    classNames: classNames,
    total: total,
    hasMore: filter.page * kStudentRegisterPageSize + pageRows.length < total,
  );
}

Future<void> _pump(
  WidgetTester tester, {
  List<Student> students = _students,
  ListDeepLink? deepLink,
}) async {
  final container = ProviderContainer(overrides: [
    studentRegisterViewProvider
        .overrideWith((ref, filter) async => _viewFor(students, filter)),
    allFeesProvider.overrideWith((ref) async => const <Fee>[]),
    userPermissionsProvider.overrideWithValue(const <String>{}),
    if (deepLink != null) listDeepLinkProvider.overrideWith((ref) => deepLink),
  ]);
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: Scaffold(body: StudentListScreen())),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('typing does not filter until the 300 ms debounce fires',
      (tester) async {
    await _pump(tester);
    expect(find.text('Ahmed Raza'), findsOneWidget);
    expect(find.text('Hassan Ali'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, 'hassan');
    // One frame later the field shows the keystrokes, but the list is
    // untouched: the filter has not committed yet.
    await tester.pump();
    expect(find.text('Ahmed Raza'), findsOneWidget);
    expect(find.text('Hassan Ali'), findsOneWidget);

    // Still untouched 299 ms in.
    await tester.pump(const Duration(milliseconds: 299));
    expect(find.text('Ahmed Raza'), findsOneWidget);

    // At 300 ms the debounce fires and the list filters (the paged
    // fetch is async, so settle before asserting the new page).
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('Ahmed Raza'), findsNothing);
    expect(find.text('Hassan Ali'), findsOneWidget);
  });

  testWidgets('class chip filters immediately (no debounce on chips)',
      (tester) async {
    await _pump(tester);

    await tester.tap(find.text('درجہ ثانیہ').first);
    await tester.pumpAndSettle();

    expect(find.text('Hassan Ali'), findsOneWidget);
    expect(find.text('Ahmed Raza'), findsNothing);
    expect(find.text('Bilal Ahmed'), findsNothing);
  });

  testWidgets('clear resets chips, search and the committed query',
      (tester) async {
    await _pump(tester);

    await tester.enterText(find.byType(TextField).first, 'hassan');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.text('Ahmed Raza'), findsNothing);

    await tester.tap(find.text('فلٹر صاف کریں'));
    await tester.pumpAndSettle();

    expect(find.text('Ahmed Raza'), findsOneWidget);
    expect(find.text('Bilal Ahmed'), findsOneWidget);
    expect(find.text('Hassan Ali'), findsOneWidget);
  });

  testWidgets('pager fetches one server page at a time (REG-P2-042)',
      (tester) async {
    final many = List<Student>.generate(
      120,
      (i) => Student(
        id: 's$i',
        tenantId: 't1',
        rollNo: '${100 + i}',
        name: 'Student ${i + 1}',
        fatherName: 'Father ${i + 1}',
        darjaId: 'd1',
        darjaName: 'درجہ اولیٰ',
        classId: 'c1',
        className: 'درجہ اولیٰ',
        isActive: true,
      ),
    );
    await _pump(tester, students: many);

    // Page 0: rows 1–50, «پچھلا» disabled, «اگلا» enabled.
    expect(find.text('Student 1'), findsOneWidget);
    expect(find.text('Student 51'), findsNothing);
    expect(find.text('1–50 / 120'), findsOneWidget);

    await tester.ensureVisible(find.text('اگلا'));
    await tester.tap(find.text('اگلا'));
    await tester.pumpAndSettle();
    expect(find.text('Student 51'), findsOneWidget);
    expect(find.text('Student 1'), findsNothing);
    expect(find.text('51–100 / 120'), findsOneWidget);

    await tester.ensureVisible(find.text('اگلا'));
    await tester.tap(find.text('اگلا'));
    await tester.pumpAndSettle();
    expect(find.text('Student 101'), findsOneWidget);
    expect(find.text('Student 51'), findsNothing);
    expect(find.text('101–120 / 120'), findsOneWidget);

    // Last page: «اگلا» is disabled — tapping it changes nothing.
    await tester.ensureVisible(find.text('اگلا'));
    await tester.tap(find.text('اگلا'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text('Student 101'), findsOneWidget);
    expect(find.text('101–120 / 120'), findsOneWidget);

    await tester.ensureVisible(find.text('پچھلا'));
    await tester.tap(find.text('پچھلا'));
    await tester.pumpAndSettle();
    expect(find.text('Student 51'), findsOneWidget);
    expect(find.text('51–100 / 120'), findsOneWidget);
  });

  testWidgets('command-palette deep link opens pre-filtered (REG-P3-014)',
      (tester) async {
    await _pump(
      tester,
      deepLink: const ListDeepLink(
        destinationId: 'student-list',
        query: '102',
      ),
    );

    // The list opens filtered to roll number 102 — the tapped record —
    // without waiting for the 300 ms debounce.
    expect(find.text('Bilal Ahmed'), findsOneWidget);
    expect(find.text('Ahmed Raza'), findsNothing);
    expect(find.text('Hassan Ali'), findsNothing);
    // The search field shows the deep-link query.
    final field = tester.widget<TextField>(find.byType(TextField).first);
    expect(field.controller?.text, '102');
  });

  testWidgets('deep link for another destination is ignored', (tester) async {
    await _pump(
      tester,
      deepLink:
          const ListDeepLink(destinationId: 'staff', query: 'Bilal Ahmed'),
    );

    expect(find.text('Ahmed Raza'), findsOneWidget);
    expect(find.text('Bilal Ahmed'), findsOneWidget);
    expect(find.text('Hassan Ali'), findsOneWidget);
  });
}
