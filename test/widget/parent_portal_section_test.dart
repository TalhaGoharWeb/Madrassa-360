// Parent portal section tests (Wave 4, REG-P2-031).
//
// Widgets under test:
//   lib/presentation/screens/dashboards/role_home.dart
//   (GenericDashboardScreen + _ParentPortalSection — the parent-only
//   section wiring the already-real parentAttendanceProvider /
//   parentResultsProvider into the UI.)
//
// The parent providers are overridden with canned data; no Supabase
// client is ever constructed. The section renders only for the `parent`
// role key.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/services/role_service.dart';
import 'package:madrasa_360/data/models/attendance_record.dart';
import 'package:madrasa_360/data/models/attendance_status.dart';
import 'package:madrasa_360/data/models/result.dart';
import 'package:madrasa_360/data/models/student.dart';
import 'package:madrasa_360/presentation/screens/dashboards/role_home.dart';
import 'package:madrasa_360/providers/announcement_provider.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/parent_portal_provider.dart';

const _child = Student(
  id: 's1',
  tenantId: 't1',
  rollNo: '12',
  name: 'احمد رضا',
  fatherName: 'محمد رضا',
  darjaId: 'd1',
  darjaName: 'درجہ اول',
  classId: 'c1',
  className: 'جماعت اول',
);

List<AttendanceRecord> _attendance() => const [
      AttendanceRecord(
        id: 'a1',
        tenantId: 't1',
        studentId: 's1',
        studentName: 'احمد رضا',
        studentRollNo: '12',
        classId: 'c1',
        teacherId: 'u-teacher',
        date: '2026-12-08',
        status: AttendanceStatus.present,
      ),
      AttendanceRecord(
        id: 'a2',
        tenantId: 't1',
        studentId: 's1',
        studentName: 'احمد رضا',
        studentRollNo: '12',
        classId: 'c1',
        teacherId: 'u-teacher',
        date: '2026-12-09',
        status: AttendanceStatus.absent,
      ),
      AttendanceRecord(
        id: 'a3',
        tenantId: 't1',
        studentId: 's1',
        studentName: 'احمد رضا',
        studentRollNo: '12',
        classId: 'c1',
        teacherId: 'u-teacher',
        date: '2026-12-10',
        status: AttendanceStatus.leave,
      ),
    ];

const _results = [
  SubjectResult(
    id: 'r1',
    tenantId: 't1',
    examId: 'e1',
    studentId: 's1',
    subject: 'ریاضی',
    marksObtained: 18,
    totalMarks: 20,
  ),
];

ProviderContainer _container({
  required List<String> roleKeys,
  List<Student> children = const [_child],
  List<AttendanceRecord> attendance = const [],
  List<SubjectResult> results = const [],
}) {
  final c = ProviderContainer(overrides: [
    currentUserProvider.overrideWithValue(const AppUser(
      id: 'u-parent',
      email: 'parent@example.com',
      name: 'والد صاحب',
      role: UserRole.parent,
    )),
    userPermissionsProvider.overrideWithValue(const {}),
    activeRoleKeysProvider.overrideWithValue(roleKeys),
    announcementListProvider.overrideWithValue(const []),
    displayNameProvider.overrideWith((ref, fallback) => 'والد صاحب'),
    parentChildrenProvider.overrideWith((ref) async => children),
    parentAttendanceProvider
        .overrideWith((ref, args) => Future.value(attendance)),
    parentResultsProvider.overrideWith((ref) async => results),
  ]);
  addTearDown(c.dispose);
  return c;
}

Future<void> _pump(
  WidgetTester tester,
  ProviderContainer c,
) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: c,
      child: const MaterialApp(home: Scaffold(body: RoleHomeScreen())),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('parent portal section (REG-P2-031)', () {
    testWidgets('parent sees child attendance counts + latest result',
        (tester) async {
      await _pump(
        tester,
        _container(
          roleKeys: const ['parent'],
          attendance: _attendance(),
          results: _results,
        ),
      );

      expect(find.text('میرے بچے — حاضری و نتائج'), findsOneWidget);
      expect(find.text('احمد رضا'), findsOneWidget);
      expect(find.textContaining('حاضر 1'), findsOneWidget);
      expect(find.textContaining('غیر حاضر 1'), findsOneWidget);
      expect(find.textContaining('چھٹی 1'), findsOneWidget);
      expect(find.textContaining('ریاضی'), findsOneWidget);
      expect(find.textContaining('18 / 20'), findsOneWidget);
    });

    testWidgets('parent with no linked child sees the honest empty state',
        (tester) async {
      await _pump(
        tester,
        _container(roleKeys: const ['parent'], children: const []),
      );

      expect(find.text('میرے بچے — حاضری و نتائج'), findsOneWidget);
      expect(
        find.textContaining('ابھی کوئی بچہ آپ کے اکاؤنٹ سے منسلک نہیں ہے'),
        findsOneWidget,
      );
    });

    testWidgets('parent with no results yet sees the honest no-result line',
        (tester) async {
      await _pump(
        tester,
        _container(
          roleKeys: const ['parent'],
          attendance: _attendance(),
          results: const [],
        ),
      );

      expect(find.text('ابھی کوئی نتیجہ درج نہیں ہوا۔'), findsOneWidget);
    });

    testWidgets('non-parent generic dashboard has no parent section',
        (tester) async {
      await _pump(tester, _container(roleKeys: const []));
      expect(find.text('میرے بچے — حاضری و نتائج'), findsNothing);
    });
  });
}
