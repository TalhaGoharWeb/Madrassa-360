// Exam-wizard marks validation tests (REG-P2-005, REG-P2-030).
//
// Widget under test:
//   lib/presentation/screens/dashboards/exam_wizard_screen.dart
//     (validateExamMark + the step-3 marks field + step-7 publish UI)
//
// What is real here:
//   * validateExamMark — the pure rule: empty = "not entered yet",
//     anything else must parse as a finite number in 0..max. NaN and
//     Infinity are rejected (double.tryParse accepts them); a value
//     above max is an error, never a silent clamp.
//   * The widget test drives the REAL wizard against a REAL in-memory
//     Drift database (LocalResultRepository, no sync engine): it
//     creates an exam, adds a subject, selects a student, then types
//     an out-of-range mark and a non-numeric mark and expects the Urdu
//     error inline; typing a valid mark clears the error; saving with
//     an error shows the blocking snackbar and writes nothing.
//
// The test overrides every provider that would touch the network
// (tenant, repository, students, darjas, permissions) — no Supabase
// client is ever constructed.

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_permissions.dart';
import 'package:madrasa_360/core/services/role_service.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/data/local/app_database.dart' as adb;
import 'package:madrasa_360/data/models/student.dart';
import 'package:madrasa_360/data/repositories/result_repository.dart';
import 'package:madrasa_360/presentation/screens/dashboards/exam_wizard_screen.dart';
import 'package:madrasa_360/providers/announcement_provider.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/dashboard_data_provider.dart';
import 'package:madrasa_360/providers/result_provider.dart';
import 'package:madrasa_360/providers/student_provider.dart';
import 'package:madrasa_360/providers/tenant_branding_provider.dart';

const _testUser = AppUser(
  id: 'u1',
  email: 'test@example.com',
  name: 'ٹیسٹ صارف',
  role: UserRole.teacher,
);

const _student = Student(
  id: 's1',
  tenantId: 't1',
  rollNo: '1',
  name: 'احمد',
  fatherName: 'محمد',
  darjaId: '',
  darjaName: '',
  classId: '',
  className: '',
);

Future<void> _pumpWizard(
  WidgetTester tester,
  ProviderContainer container,
) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: Scaffold(body: ExamWizardScreen())),
    ),
  );
  await tester.pumpAndSettle();
}

ProviderContainer _container(adb.AppDatabase db) {
  final container = ProviderContainer(overrides: [
    currentUserProvider.overrideWithValue(_testUser),
    userPermissionsProvider.overrideWithValue({
      AppPermissions.viewExams,
      AppPermissions.createExams,
      AppPermissions.enterResults,
      AppPermissions.viewResults,
      AppPermissions.viewStudents,
    }),
    activeRoleKeysProvider.overrideWithValue(const ['mumtahin']),
    announcementListProvider.overrideWithValue(const []),
    tenantModulesProvider.overrideWith((ref) async =>
        {'fees', 'academics', 'hostel', 'library', 'exams', 'reports'}),
    currentTenantIdProvider.overrideWithValue('t1'),
    resultRepositoryProvider.overrideWithValue(LocalResultRepository(db, null)),
    allStudentsProvider.overrideWith((ref) async => [_student]),
    safeDarjaListProvider.overrideWith((ref) async => const []),
  ]);
  addTearDown(container.dispose);
  return container;
}

Finder _fieldWithLabel(String label) => find.ancestor(
      of: find.text(label),
      matching: find.byType(TextField),
    );

Future<void> _goToMarksStep(WidgetTester tester) async {
  // Step 0 — exam header.
  await tester.enterText(_fieldWithLabel('امتحان کا نام'), 'سہ ماہی امتحان');
  await tester.pump();
  await tester.tap(find.text('آگے'));
  await tester.pumpAndSettle();
  expect(find.text('مضامین'), findsOneWidget);

  // Step 1 — one subject, total 100.
  await tester.enterText(_fieldWithLabel('مضمون 1'), 'قرآن');
  await tester.enterText(_fieldWithLabel('کل نمبر'), '100');
  await tester.pump();
  await tester.tap(find.text('آگے'));
  await tester.pumpAndSettle();
  expect(find.text('1 طلبہ منتخب'), findsOneWidget);

  // Step 2 — the single student is selected by default.
  await tester.tap(find.text('آگے'));
  await tester.pumpAndSettle();
  expect(find.text('کل نمبر: 100'), findsOneWidget);
}

void main() {
  group('validateExamMark (REG-P2-005)', () {
    test('empty means "not entered yet" — not an error', () {
      expect(validateExamMark('', 100), isNull);
      expect(validateExamMark('   ', 100), isNull);
    });

    test('valid marks pass, including boundaries and decimals', () {
      expect(validateExamMark('0', 100), isNull);
      expect(validateExamMark('100', 100), isNull);
      expect(validateExamMark('85', 100), isNull);
      expect(validateExamMark('85.5', 100), isNull);
      expect(validateExamMark(' 42 ', 100), isNull);
    });

    test('non-numeric input is an error, not a silent drop', () {
      expect(validateExamMark('abc', 100), 'صحیح نمبر لکھیں');
      expect(validateExamMark('12a', 100), 'صحیح نمبر لکھیں');
      expect(validateExamMark('—', 100), 'صحیح نمبر لکھیں');
    });

    test('NaN and Infinity are rejected (tryParse accepts them)', () {
      expect(validateExamMark('NaN', 100), 'صحیح نمبر لکھیں');
      expect(validateExamMark('Infinity', 100), 'صحیح نمبر لکھیں');
      expect(validateExamMark('-Infinity', 100), 'صحیح نمبر لکھیں');
    });

    test('out of range is an error naming the range — never clamped', () {
      expect(validateExamMark('101', 100), 'نمبر 0 سے 100 تک ہونا چاہیے');
      expect(validateExamMark('150', 100), 'نمبر 0 سے 100 تک ہونا چاہیے');
      expect(validateExamMark('-5', 100), 'نمبر 0 سے 100 تک ہونا چاہیے');
      expect(validateExamMark('50.5', 50), 'نمبر 0 سے 50 تک ہونا چاہیے');
    });
  });

  group('step-3 marks field (REG-P2-005)', () {
    testWidgets('out-of-range and non-numeric marks show an inline error',
        (tester) async {
      final db = adb.AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await _pumpWizard(tester, _container(db));
      await _goToMarksStep(tester);

      final field = find.byType(TextFormField);
      expect(field, findsOneWidget);

      await tester.enterText(field, '150');
      await tester.pump();
      expect(find.text('نمبر 0 سے 100 تک ہونا چاہیے'), findsOneWidget);

      await tester.enterText(field, 'abc');
      await tester.pump();
      expect(find.text('صحیح نمبر لکھیں'), findsOneWidget);
      expect(find.text('نمبر 0 سے 100 تک ہونا چاہیے'), findsNothing);

      await tester.enterText(field, '85');
      await tester.pump();
      expect(find.text('صحیح نمبر لکھیں'), findsNothing);
      expect(find.text('نمبر 0 سے 100 تک ہونا چاہیے'), findsNothing);
    });

    testWidgets('saving with an error is blocked and writes nothing',
        (tester) async {
      final db = adb.AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = _container(db);
      await _pumpWizard(tester, container);
      await _goToMarksStep(tester);

      final field = find.byType(TextFormField);
      await tester.enterText(field, '150');
      await tester.pump();
      expect(find.text('نمبر 0 سے 100 تک ہونا چاہیے'), findsOneWidget);

      await tester.tap(find.textContaining('کے نمبر محفوظ کریں'));
      await tester.pumpAndSettle();
      expect(
          find.text('کچھ نمبروں میں غلطی ہے — پہلے درست کریں'), findsOneWidget);

      // Nothing reached the repository: the errored mark was not
      // silently dropped into a save, and no row was written.
      final repo = container.read(resultRepositoryProvider);
      final exams = await repo.getExams(tenantId: 't1');
      expect(exams, hasLength(1));
      final saved = await repo.getStudentSubjectResults(
        studentId: 's1',
        examId: exams.single.id,
        tenantId: 't1',
        includeUnpublished: true,
      );
      expect(saved, isEmpty);
    });

    testWidgets('a valid mark saves through the repository', (tester) async {
      final db = adb.AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = _container(db);
      await _pumpWizard(tester, container);
      await _goToMarksStep(tester);

      await tester.enterText(find.byType(TextFormField), '85');
      await tester.pump();
      await tester.tap(find.textContaining('کے نمبر محفوظ کریں'));
      await tester.pumpAndSettle();
      expect(find.text('1 طلبہ کے نمبر محفوظ ہو گئے'), findsOneWidget);

      final repo = container.read(resultRepositoryProvider);
      final exams = await repo.getExams(tenantId: 't1');
      final saved = await repo.getStudentSubjectResults(
        studentId: 's1',
        examId: exams.single.id,
        tenantId: 't1',
        includeUnpublished: true,
      );
      expect(saved, hasLength(1));
      expect(saved.single.marksObtained, 85);
      expect(saved.single.totalMarks, 100);
    });
  });
}
