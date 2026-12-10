/// Admin register screen: search debounce (REG-P3-065).
///
/// Typing in the search field must NOT refilter per keystroke: the full
/// list stays visible until 300 ms after the last keystroke, then the
/// committed query filters. Class chips still filter immediately
/// (no debounce on chips).

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/data/models/fee.dart';
import 'package:madrasa_360/data/models/student.dart';
import 'package:madrasa_360/presentation/screens/admin/student_list_screen.dart';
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

Future<void> _pump(WidgetTester tester) async {
  final container = ProviderContainer(overrides: [
    allStudentsAdminProvider.overrideWith((ref) async => _students),
    allFeesProvider.overrideWith((ref) async => const <Fee>[]),
    userPermissionsProvider.overrideWithValue(const <String>{}),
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

    // At 300 ms the debounce fires and the list filters.
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump();
    expect(find.text('Ahmed Raza'), findsNothing);
    expect(find.text('Hassan Ali'), findsOneWidget);
  });

  testWidgets('class chip filters immediately (no debounce on chips)',
      (tester) async {
    await _pump(tester);

    await tester.tap(find.text('درجہ ثانیہ').first);
    await tester.pump();

    expect(find.text('Hassan Ali'), findsOneWidget);
    expect(find.text('Ahmed Raza'), findsNothing);
    expect(find.text('Bilal Ahmed'), findsNothing);
  });

  testWidgets('clear resets chips, search and the committed query',
      (tester) async {
    await _pump(tester);

    await tester.enterText(find.byType(TextField).first, 'hassan');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(find.text('Ahmed Raza'), findsNothing);

    await tester.tap(find.text('فلٹر صاف کریں'));
    await tester.pump();

    expect(find.text('Ahmed Raza'), findsOneWidget);
    expect(find.text('Bilal Ahmed'), findsOneWidget);
    expect(find.text('Hassan Ali'), findsOneWidget);
  });
}
