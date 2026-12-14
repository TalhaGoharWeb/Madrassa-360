/// Wave H1 (deep audit 2026-12-14, Area 4 + Code M3/M5 residuals):
///
/// * N-H1 dirty registry: results marks entry + certificates form
///   prompt «تبدیلیاں محفوظ نہیں ہوئیں» on shell switch
///   (M360DirtyRegistry.confirmLeave), keep-editing stays,
///   discard clears.
/// * Form validation: autovalidate-on-interaction + scroll to
///   first error (m360ValidateForm shared pattern).
/// * Silent error→empty: canteen summary chips, schedule slot,
///   parent fee-history — honest Urdu error + retry, never fake
///   empty.
/// * Search: announcements + homework list filtering.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_permissions.dart';
import 'package:madrasa_360/core/design/m360.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/data/models/announcement.dart';
import 'package:madrasa_360/data/models/daily_records.dart';
import 'package:madrasa_360/data/models/homework.dart';
import 'package:madrasa_360/data/models/student.dart';
import 'package:madrasa_360/presentation/screens/canteen/canteen_screen.dart';
import 'package:madrasa_360/presentation/screens/certificates/certificates_screen.dart';
import 'package:madrasa_360/presentation/screens/common/announcements_screen.dart';
import 'package:madrasa_360/presentation/screens/homework/homework_screen.dart';
import 'package:madrasa_360/presentation/screens/parent/fee_history_screen.dart';
import 'package:madrasa_360/presentation/screens/teacher/results_screen.dart';
import 'package:madrasa_360/presentation/widgets/dashboard/schedule_slot.dart';
import 'package:madrasa_360/providers/announcement_provider.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/canteen_provider.dart';
import 'package:madrasa_360/providers/day_schedule_provider.dart';
import 'package:madrasa_360/providers/homework_provider.dart';
import 'package:madrasa_360/providers/parent_portal_provider.dart';
import 'package:madrasa_360/providers/result_provider.dart';
import 'package:madrasa_360/providers/teacher_portal_provider.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Seeded announcements; load() is a no-op so the screen's
/// initState reload cannot wipe the seed.
class _SeededAnnouncements extends AnnouncementNotifier {
  _SeededAnnouncements(super.ref) {
    state = const AnnouncementState(announcements: [
      Announcement(tenantId: 't1', title: 'عید کی چھٹی', body: 'کل چھٹی ہے'),
      Announcement(tenantId: 't1', title: 'امتحان کا شیڈول', body: 'پیر سے'),
    ]);
  }

  @override
  Future<void> load({String? madrasaId}) async {}
}

Future<void> _pump(
  WidgetTester tester, {
  required Widget screen,
  List<Override> overrides = const [],
  bool dark = false,
}) async {
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(body: screen),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

Student _student(int i) => Student(
      id: 's$i',
      tenantId: 't1',
      rollNo: '${100 + i}',
      name: 'طالب علم $i',
      fatherName: 'والد $i',
      darjaId: 'd1',
      darjaName: 'درجہ اول',
      classId: 'c1',
      className: 'جماعت اول',
    );

void main() {
  setUpAll(() async {
    // HomeworkScreen's date bar formats an Urdu long date.
    await initializeDateFormatting('ur');
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'http://127.0.0.1:54321',
      publishableKey: 'widget-test-anon-key',
    );
  });
  setUp(M360DirtyRegistry.clearForTest);
  tearDown(M360DirtyRegistry.clearForTest);

  group('N-H1 dirty registry — results marks entry', () {
    Future<void> pumpResults(WidgetTester tester) async {
      await _pump(
        tester,
        screen: const ResultsScreen(),
        overrides: [
          currentTenantIdProvider.overrideWithValue('t1'),
          teacherAssignedClassesProvider.overrideWith((ref) async =>
              const [AssignedClass(id: 'c1', name: 'جماعت اول')]),
          teacherAssignmentsProvider.overrideWith((ref) async => const [
                TeacherClassAssignment(
                  id: 'a1',
                  tenantId: 't1',
                  teacherUserId: 'u1',
                  classId: 'c1',
                  className: 'جماعت اول',
                  subject: 'فقہ',
                ),
              ]),
          teacherClassStudentsProvider('c1')
              .overrideWith((ref) async => [_student(1), _student(2)]),
          allResultsProvider.overrideWith((ref) async => const []),
        ],
      );
      await tester.pumpAndSettle();
      // Entry tab.
      await tester.tap(find.text('نتیجہ درج کریں'));
      await tester.pumpAndSettle();
      // Pick the class so the roster + marks fields render.
      await tester.tap(find.text('جماعت منتخب کریں').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('جماعت اول').last);
      await tester.pumpAndSettle();
    }

    testWidgets('typed marks prompt on shell switch; discard clears',
        (tester) async {
      await pumpResults(tester);
      expect(M360DirtyRegistry.hasDirty(), isFalse);

      final marksField = find.byType(TextField).first;
      await tester.ensureVisible(marksField);
      await tester.enterText(marksField, '85');
      await tester.pump();
      expect(M360DirtyRegistry.hasDirty(), isTrue);

      // Shell destination switch asks first.
      final context = tester.element(find.byType(ResultsScreen));
      final leave = M360DirtyRegistry.confirmLeave(context);
      await tester.pumpAndSettle();
      expect(find.text('تبدیلیاں محفوظ نہیں ہوئیں'), findsOneWidget);
      // Keep editing: switch is refused, marks stay.
      await tester.tap(find.text('ترمیم جاری رکھیں'));
      await tester.pumpAndSettle();
      expect(await leave, isFalse);
      expect(M360DirtyRegistry.hasDirty(), isTrue);

      // Discard: switch proceeds and marks are cleared.
      final leave2 = M360DirtyRegistry.confirmLeave(context);
      await tester.pumpAndSettle();
      await tester.tap(find.text('تبدیلیاں چھوڑ دیں'));
      await tester.pumpAndSettle();
      expect(await leave2, isTrue);
      expect(M360DirtyRegistry.hasDirty(), isFalse);
      expect(tester.takeException(), isNull);
    });
  });

  group('N-H1 dirty registry — certificates form', () {
    testWidgets('typed option prompts on shell switch (dark)', (tester) async {
      await _pump(
        tester,
        dark: true,
        screen: const CertificatesScreen(),
        overrides: [
          currentTenantIdProvider.overrideWithValue('t1'),
          userPermissionsProvider
              .overrideWithValue({AppPermissions.issueCertificates}),
        ],
      );
      await tester.pumpAndSettle();
      expect(M360DirtyRegistry.hasDirty(), isFalse);

      // Wifaq form has typed option fields.
      await tester.scrollUntilVisible(
        find.text('وفاق امتحانی داخلہ فارم'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('وفاق امتحانی داخلہ فارم').first);
      await tester.pumpAndSettle();
      // Type alone is not work.
      expect(M360DirtyRegistry.hasDirty(), isFalse);

      await tester.scrollUntilVisible(
        find.text('ضلع (اختیاری)'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      final districtField = find.ancestor(
        of: find.text('ضلع (اختیاری)'),
        matching: find.byType(TextField),
      );
      await tester.enterText(districtField.first, 'قصور');
      await tester.pump();
      expect(M360DirtyRegistry.hasDirty(), isTrue);

      final context = tester.element(find.byType(CertificatesScreen));
      final leave = M360DirtyRegistry.confirmLeave(context);
      await tester.pumpAndSettle();
      expect(find.text('تبدیلیاں محفوظ نہیں ہوئیں'), findsOneWidget);
      await tester.tap(find.text('تبدیلیاں چھوڑ دیں'));
      await tester.pumpAndSettle();
      expect(await leave, isTrue);
      expect(M360DirtyRegistry.hasDirty(), isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('validation notice + scroll anchor on missing student',
        (tester) async {
      await _pump(
        tester,
        screen: const CertificatesScreen(),
        overrides: [
          currentTenantIdProvider.overrideWithValue('t1'),
          userPermissionsProvider
              .overrideWithValue({AppPermissions.issueCertificates}),
        ],
      );
      await tester.pumpAndSettle();
      // Default type (admission form) needs a student; submit
      // without one from the bottom of the long form.
      await tester.scrollUntilVisible(
        find.text('پیش نظارہ'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('پیش نظارہ'));
      await tester.pumpAndSettle();
      expect(find.text('براہ کرم طالب علم منتخب کریں۔'), findsOneWidget);
      // Scrolled back up: the student section is visible again.
      expect(find.text('نام یا رول نمبر سے تلاش کریں...'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('form validation pattern', () {
    testWidgets('autovalidate on interaction + scroll to first error',
        (tester) async {
      final formKey = GlobalKey<FormState>();
      final scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      await _pump(
        tester,
        screen: Form(
          key: formKey,
          autovalidateMode: AutovalidateMode.onUserInteraction,
          child: ListView(
            controller: scrollController,
            children: [
              M360TextField(
                label: 'نام',
                validator: (v) =>
                    (v == null || v.trim().isEmpty) ? 'نام درج کریں' : null,
              ),
              const SizedBox(height: 900),
              Builder(
                builder: (context) => M360PrimaryButton(
                  label: 'محفوظ کریں',
                  onPressed: () => m360ValidateForm(formKey),
                ),
              ),
            ],
          ),
        ),
      );
      // Fresh form: no error before interaction/submit.
      expect(find.text('نام درج کریں'), findsNothing);
      // Scroll to the save button at the bottom and submit empty.
      scrollController.jumpTo(scrollController.position.maxScrollExtent);
      await tester.pumpAndSettle();
      await tester.tap(find.text('محفوظ کریں'));
      await tester.pumpAndSettle();
      // Scrolled back to the first errored field.
      expect(find.text('نام درج کریں'), findsOneWidget);
      expect(scrollController.position.pixels, lessThan(100));
      // Autovalidate: typing clears the error without resubmit.
      await tester.enterText(find.byType(TextField).first, 'احمد');
      await tester.pumpAndSettle();
      expect(find.text('نام درج کریں'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('silent error→empty residuals', () {
    testWidgets('canteen summary chips error is honest + retry',
        (tester) async {
      var salesCalls = 0;
      await _pump(
        tester,
        screen: const CanteenScreen(),
        overrides: [
          currentTenantIdProvider.overrideWithValue('t1'),
          userPermissionsProvider
              .overrideWithValue({AppPermissions.viewCanteen}),
          canteenItemsProvider.overrideWith((ref) async => const []),
          canteenTodaySalesProvider.overrideWith((ref) async {
            salesCalls++;
            throw StateError('offline');
          }),
        ],
      );
      await tester.pumpAndSettle();
      expect(find.text('آج کی فروخت کا خلاصہ لوڈ نہیں ہو سکا'), findsOneWidget);
      expect(find.textContaining('آج کی فروخت:'), findsNothing);
      final before = salesCalls;
      await tester.tap(find.text('دوبارہ کوشش کریں').first);
      await tester.pumpAndSettle();
      expect(salesCalls, greaterThan(before));
      expect(tester.takeException(), isNull);
    });

    testWidgets('schedule slot error is honest + retry, not fake-empty',
        (tester) async {
      var calls = 0;
      final provider = FutureProvider<List<DayScheduleEvent>>((ref) async {
        calls++;
        throw StateError('offline');
      });
      await _pump(
        tester,
        screen: ScheduleSlot(scheduleProvider: provider),
      );
      await tester.pumpAndSettle();
      expect(
          find.textContaining('آج کا شیڈول لوڈ نہیں ہو سکا'), findsOneWidget);
      expect(find.text('آج کے لیے کوئی شیڈول درج نہیں ہے'), findsNothing);
      final before = calls;
      await tester.tap(find.text('دوبارہ کوشش کریں'));
      await tester.pumpAndSettle();
      expect(calls, greaterThan(before));
      expect(tester.takeException(), isNull);
    });

    testWidgets('parent fee-history error has retry (no dead-end)',
        (tester) async {
      var feeCalls = 0;
      await _pump(
        tester,
        screen: const FeeHistoryScreen(),
        overrides: [
          parentFeesProvider.overrideWith((ref) async {
            feeCalls++;
            throw StateError('offline');
          }),
          parentChildrenProvider.overrideWith((ref) async => const []),
        ],
      );
      await tester.pumpAndSettle();
      expect(find.text('فیس لوڈ نہیں ہو سکی'), findsOneWidget);
      expect(find.text('کوئی فیس ریکارڈ نہیں'), findsNothing);
      final before = feeCalls;
      await tester.tap(find.text('دوبارہ کوشش کریں'));
      await tester.pumpAndSettle();
      expect(feeCalls, greaterThan(before));
      expect(tester.takeException(), isNull);
    });
  });

  group('search', () {
    testWidgets('announcements search filters loaded list', (tester) async {
      await _pump(
        tester,
        screen: const AnnouncementsScreen(),
        overrides: [
          currentTenantIdProvider.overrideWithValue(null),
          announcementProvider.overrideWith(_SeededAnnouncements.new),
        ],
      );
      await tester.pumpAndSettle();
      expect(find.text('عید کی چھٹی'), findsOneWidget);
      expect(find.text('امتحان کا شیڈول'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, 'عید');
      await tester.pumpAndSettle();
      expect(find.text('عید کی چھٹی'), findsOneWidget);
      expect(find.text('امتحان کا شیڈول'), findsNothing);
      await tester.enterText(find.byType(TextField).first, 'ناموجود');
      await tester.pumpAndSettle();
      expect(find.text('تلاش سے کوئی اعلان نہیں ملا'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('homework search filters loaded day items', (tester) async {
      Homework hw(String id, String subject, String title) => Homework(
            id: id,
            tenantId: 't1',
            classId: 'c1',
            subject: subject,
            title: title,
            assignedOn: '2026-12-14',
            dueOn: '2026-12-15',
          );
      await _pump(
        tester,
        screen: const HomeworkScreen(),
        overrides: [
          currentTenantIdProvider.overrideWithValue('t1'),
          userPermissionsProvider
              .overrideWithValue({AppPermissions.viewHomework}),
          homeworkClassesProvider.overrideWith(
              (ref) async => const [RecordClass(id: 'c1', name: 'جماعت اول')]),
          homeworkDayProvider.overrideWith((ref, params) async => (
                students: const <RecordStudent>[],
                items: [
                  HomeworkListItem(
                    homework: hw('h1', 'فقہ', 'باب الطہارت پڑھیں'),
                    tally:
                        const HomeworkTally(done: 1, notDone: 0, unmarked: 2),
                  ),
                  HomeworkListItem(
                    homework: hw('h2', 'نحو', 'فاعل کی مشق'),
                    tally:
                        const HomeworkTally(done: 0, notDone: 1, unmarked: 2),
                  ),
                ],
                completions: const <String, Map<String, HomeworkCompletion>>{},
              )),
        ],
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('باب الطہارت'), findsOneWidget);
      expect(find.textContaining('فاعل کی مشق'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, 'نحو');
      await tester.pumpAndSettle();
      expect(find.textContaining('باب الطہارت'), findsNothing);
      expect(find.textContaining('فاعل کی مشق'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
