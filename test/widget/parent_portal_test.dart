// Parent portal screens (Phase 14a).
//
// Widgets under test:
//   lib/presentation/screens/parent/parent_portal_screen.dart
//   (ParentPortalScreen + ParentChildScreen)
//
// All parent providers are overridden with canned data; no Supabase
// client is ever constructed. The unlinked-child case is the
// security-critical one: a forged id must render the refusal and
// none of the other child's data.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/data/models/academic_calendar.dart';
import 'package:madrasa_360/data/models/announcement.dart';
import 'package:madrasa_360/data/models/attendance_record.dart';
import 'package:madrasa_360/data/models/attendance_status.dart';
import 'package:madrasa_360/data/models/daily_records.dart';
import 'package:madrasa_360/data/models/fee.dart';
import 'package:madrasa_360/data/models/finance.dart';
import 'package:madrasa_360/data/models/result.dart';
import 'package:madrasa_360/data/models/student.dart';
import 'package:madrasa_360/presentation/screens/parent/parent_portal_screen.dart';
import 'package:madrasa_360/providers/academic_calendar_provider.dart';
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

const _otherChild = Student(
  id: 's2',
  tenantId: 't1',
  rollNo: '13',
  name: 'بلال احمد',
  fatherName: 'خالد احمد',
  darjaId: 'd1',
  darjaName: 'درجہ اول',
  classId: 'c1',
  className: 'جماعت اول',
);

String _today() => DateTime.now().toIso8601String().substring(0, 10);

List<AttendanceRecord> _attendance() => [
      AttendanceRecord(
        id: 'a1',
        tenantId: 't1',
        studentId: 's1',
        studentName: 'احمد رضا',
        studentRollNo: '12',
        classId: 'c1',
        teacherId: 'u1',
        date: _today(),
        status: AttendanceStatus.present,
      ),
    ];

const _fees = [
  Fee.paisa(
    id: 'f1',
    tenantId: 't1',
    studentId: 's1',
    studentName: 'احمد رضا',
    studentClass: 'جماعت اول',
    month: '2026-12',
    amountDuePaisa: 200000,
    amountPaidPaisa: 200000,
    dueDate: '2026-12-10',
    paidDate: '2026-12-05',
    status: FeeStatus.paid,
  ),
  // Another child's fee must never render in s1's tab.
  Fee.paisa(
    id: 'f2',
    tenantId: 't1',
    studentId: 's2',
    studentName: 'بلال احمد',
    studentClass: 'جماعت اول',
    month: '2026-12',
    amountDuePaisa: 999900,
    amountPaidPaisa: 0,
    dueDate: '2026-12-10',
    status: FeeStatus.pending,
  ),
];

final _payments = [
  Payment(
    id: 'p1',
    tenantId: 't1',
    studentId: 's1',
    amount: 200000, // paisa → 2,000 روپے
    paymentDate: DateTime(2026, 12, 5),
    method: PaymentMethod.cash,
    receiptNumber: 'R-101',
    status: DocStatus.posted,
  ),
];

const _exams = [
  Exam(
    id: 'e1',
    tenantId: 't1',
    name: 'ششماہی امتحان',
    examDate: '2026-12-01',
    totalMarks: 100,
    status: ExamStatus.published,
  ),
];

const _results = [
  SubjectResult(
    id: 'r1',
    tenantId: 't1',
    examId: 'e1',
    studentId: 's1',
    subject: 'ریاضی',
    marksObtained: 45,
    totalMarks: 50,
  ),
  // Draft-exam row (exam not in the published list): must be dropped.
  SubjectResult(
    id: 'r2',
    tenantId: 't1',
    examId: 'e-draft',
    studentId: 's1',
    subject: 'خفیہ مضمون',
    marksObtained: 10,
    totalMarks: 50,
  ),
];

ProviderContainer _container({
  List<String> childIds = const ['s1'],
  List<Student> children = const [_child],
}) {
  final c = ProviderContainer(overrides: [
    parentChildIdsProvider.overrideWith((ref) async => childIds),
    parentChildrenProvider.overrideWith((ref) async => children),
    parentAnnouncementsProvider.overrideWith(
      (ref) async => [
        Announcement(
          id: 'ann1',
          tenantId: 't1',
          title: 'چھٹی کا اعلان',
          body: 'کل مدرسہ بند رہے گا',
          target: AnnouncementTarget.parents,
          createdAt: DateTime(2026, 12, 12),
        ),
      ],
    ),
    parentFeesProvider.overrideWith((ref) async => _fees),
    parentPaymentsProvider.overrideWith((ref) async => _payments),
    parentResultsProvider.overrideWith((ref) async => _results),
    parentPublishedExamsProvider.overrideWith((ref) async => _exams),
    parentAttendanceProvider
        .overrideWith((ref, args) => Future.value(_attendance())),
    parentHifzProgressProvider.overrideWith(
      (ref) async => {
        's1': const StudentHifzProgress(
          tenantId: 't1',
          studentId: 's1',
          track: HifzTrack.hifz,
          currentPara: 6,
          completedParas: 5,
        ),
      },
    ),
    parentHifzRecentProvider.overrideWith(
      (ref) async => [
        HifzDailyRecord(
          id: 'h1',
          tenantId: 't1',
          studentId: 's1',
          recordDate: _today(),
          track: HifzTrack.hifz,
          sabaqPara: 6,
          sabaqGrade: HifzGrade.excellent,
        ),
      ],
    ),
    parentNamazRecentProvider.overrideWith(
      (ref) async => [
        NamazDailyRecord(
          id: 'n1',
          tenantId: 't1',
          studentId: 's1',
          recordDate: _today(),
          prayers: const {
            Prayer.fajr: NamazStatus.masjid,
            Prayer.dhuhr: NamazStatus.home,
          },
        ),
      ],
    ),
    parentTarbiyatRecentProvider
        .overrideWith((ref) async => const <TarbiyatDailyRecord>[]),
    academicCalendarProvider
        .overrideWith((ref) async => AcademicCalendar.fallback('t1')),
  ]);
  addTearDown(c.dispose);
  return c;
}

Future<void> _pump(
  WidgetTester tester,
  ProviderContainer c,
  Widget home, {
  ThemeData? theme,
}) async {
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        theme: theme ?? AppTheme.lightTheme,
        home: Scaffold(body: home),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('parent portal home (phase 14a)', () {
    testWidgets('shows linked child + announcements at 360px', (tester) async {
      await _pump(tester, _container(), const ParentPortalScreen());

      expect(find.text('میرے بچے'), findsOneWidget);
      expect(find.text('احمد رضا'), findsOneWidget);
      expect(find.textContaining('درجہ اول'), findsOneWidget);
      expect(find.text('اعلانات'), findsOneWidget);
      expect(find.text('چھٹی کا اعلان'), findsOneWidget);
      // The unlinked other child is nowhere on the home.
      expect(find.text('بلال احمد'), findsNothing);
    });

    testWidgets('no linked child → honest empty state', (tester) async {
      await _pump(
        tester,
        _container(childIds: const [], children: const []),
        const ParentPortalScreen(),
      );

      expect(find.text('کوئی بچہ منسلک نہیں'), findsOneWidget);
      expect(find.textContaining('انتظامیہ سے رابطہ'), findsOneWidget);
    });

    testWidgets('dark mode renders at 360px', (tester) async {
      await _pump(
        tester,
        _container(),
        const ParentPortalScreen(),
        theme: AppTheme.darkTheme,
      );
      expect(find.text('احمد رضا'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('parent child detail (phase 14a)', () {
    testWidgets('attendance tab shows this-month summary', (tester) async {
      await _pump(
        tester,
        _container(),
        const ParentChildScreen(childId: 's1'),
      );

      expect(find.text('احمد رضا'), findsOneWidget);
      expect(find.textContaining('اس مہینے کی حاضری'), findsOneWidget);
      expect(find.textContaining('حاضر: 1 دن'), findsOneWidget);
    });

    testWidgets('fees tab shows own fees + receipt, never the other child',
        (tester) async {
      await _pump(
        tester,
        _container(),
        const ParentChildScreen(childId: 's1'),
      );
      await tester.tap(find.text('فیس'));
      await tester.pumpAndSettle();

      expect(find.text('دسمبر 2026'), findsOneWidget);
      expect(find.textContaining('رسید: R-101'), findsOneWidget);
      // Other child's 9,999 fee must not appear anywhere.
      expect(find.textContaining('9,999'), findsNothing);
    });

    testWidgets('results tab shows published exam only', (tester) async {
      await _pump(
        tester,
        _container(),
        const ParentChildScreen(childId: 's1'),
      );
      await tester.tap(find.text('نتیجہ'));
      await tester.pumpAndSettle();

      expect(find.text('ششماہی امتحان'), findsOneWidget);
      expect(find.text('ریاضی'), findsOneWidget);
      expect(find.text('45 / 50'), findsOneWidget);
      // Draft-exam subject is dropped client-side too.
      expect(find.text('خفیہ مضمون'), findsNothing);
    });

    testWidgets('hifz-namaz tab shows progress + records', (tester) async {
      await _pump(
        tester,
        _container(),
        const ParentChildScreen(childId: 's1'),
      );
      await tester.ensureVisible(find.text('حفظ و نماز'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('حفظ و نماز'));
      await tester.pumpAndSettle();

      expect(find.textContaining('مکمل پارے: 5 از 30'), findsOneWidget);
      expect(find.textContaining('سبق: پارہ 6'), findsOneWidget);
      expect(find.textContaining('فجر: مسجد'), findsOneWidget);
    });

    testWidgets('unlinked child id → refusal, no data', (tester) async {
      await _pump(
        tester,
        _container(children: const [_child, _otherChild]),
        const ParentChildScreen(childId: 's2'),
      );

      expect(find.text('یہ طالب علم منسلک نہیں'), findsOneWidget);
      expect(find.text('بلال احمد'), findsNothing);
      expect(find.text('حاضری'), findsNothing);
    });
  });
}
