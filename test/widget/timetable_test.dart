/// نظام الاوقات — ویجٹ ٹیسٹ
/// Timetable widget tests (Phase 15a): class day view at 360px,
/// permission gating, cell editor save + clash surface, periods
/// setup, copy day, my-schedule, parent-portal tab, dark pump.
///
/// Data comes from a fake repository via provider override; the
/// real screens, providers and permission gates run.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:madrasa_360/core/constants/app_permissions.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/data/models/daily_records.dart';
import 'package:madrasa_360/data/models/student.dart';
import 'package:madrasa_360/data/models/timetable.dart';
import 'package:madrasa_360/data/repositories/timetable_repository.dart';
import 'package:madrasa_360/presentation/screens/parent/parent_portal_screen.dart';
import 'package:madrasa_360/presentation/screens/timetable/timetable_screen.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/parent_portal_provider.dart';
import 'package:madrasa_360/providers/timetable_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'fake_auth_repository.dart';

int get _today => DateTime.now().weekday;

class FakeTimetableRepository implements ITimetableRepository {
  final List<TimetableEntry> savedEntries = [];
  final List<TimetablePeriod> savedPeriods = [];

  static const _periods = [
    TimetablePeriod(
      id: 'p1',
      tenantId: 't1',
      name: 'پہلا پیریڈ',
      startMinutes: 480,
      endMinutes: 525,
      sortOrder: 0,
    ),
    TimetablePeriod(
      id: 'p2',
      tenantId: 't1',
      name: 'ناشتہ',
      startMinutes: 525,
      endMinutes: 555,
      sortOrder: 1,
      isBreak: true,
    ),
    TimetablePeriod(
      id: 'p3',
      tenantId: 't1',
      name: 'دوسرا پیریڈ',
      startMinutes: 555,
      endMinutes: 600,
      sortOrder: 2,
    ),
  ];

  List<TimetableEntry> get _seed => [
        TimetableEntry(
          id: 'e1',
          tenantId: 't1',
          classId: 'c1',
          periodId: 'p3',
          weekday: _today,
          subject: 'فقہ',
          teacherId: 'st2',
          teacherName: 'استاد بلال',
          room: '3',
        ),
        // Another class, same first period, teacher st1 — clash bait.
        TimetableEntry(
          id: 'e2',
          tenantId: 't1',
          classId: 'c2',
          periodId: 'p1',
          weekday: _today,
          subject: 'عربی',
          teacherId: 'st1',
          teacherName: 'استاد احمد',
        ),
      ];

  @override
  Future<List<RecordClass>> listClasses({required String tenantId}) async =>
      const [
        RecordClass(id: 'c1', name: 'جماعت اول', darjaName: 'درجہ اول'),
        RecordClass(id: 'c2', name: 'جماعت دوم', darjaName: 'درجہ اول'),
      ];

  @override
  Future<List<TimetableTeacher>> listTeachers(
          {required String tenantId}) async =>
      const [
        TimetableTeacher(id: 'st1', name: 'استاد احمد', designation: 'استاد'),
        TimetableTeacher(id: 'st2', name: 'استاد بلال', designation: 'استاد'),
      ];

  @override
  Future<List<TimetablePeriod>> listPeriods({required String tenantId}) async =>
      _periods;

  @override
  Future<List<TimetableEntry>> entriesForClass({
    required String tenantId,
    required String classId,
  }) async =>
      [
        for (final e in _seed)
          if (e.classId == classId) e,
        for (final e in savedEntries)
          if (e.classId == classId) e,
      ];

  @override
  Future<List<TimetableEntry>> allEntries({required String tenantId}) async =>
      [..._seed, ...savedEntries];

  @override
  Future<String?> staffIdForUser({
    required String tenantId,
    required String userId,
  }) async =>
      'st2';

  @override
  Future<List<TimetableEntry>> entriesForTeacherUser({
    required String tenantId,
    required String userId,
  }) async =>
      [
        for (final e in _seed)
          if (e.teacherId == 'st2') e
      ];

  @override
  Future<TimetablePeriod> savePeriod(TimetablePeriod period) async {
    savedPeriods.add(period);
    return period;
  }

  @override
  Future<void> deletePeriod(
      {required String tenantId, required String id}) async {}

  @override
  Future<void> saveEntry(TimetableEntry entry) async {
    savedEntries.add(entry);
  }

  @override
  Future<void> saveEntries(List<TimetableEntry> entries) async {
    savedEntries.addAll(entries);
  }

  @override
  Future<void> deleteEntry({
    required String tenantId,
    required String classId,
    required String periodId,
    required int weekday,
  }) async {}
}

const _allCodes = {
  AppPermissions.viewTimetable,
  AppPermissions.manageTimetable,
};

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await initializeDateFormatting('ur');
    await Supabase.initialize(
      url: 'http://127.0.0.1:54321',
      publishableKey: 'widget-test-anon-key',
    );
  });

  late FakeAuthRepository fakeAuth;
  late FakeTimetableRepository fakeRepo;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    fakeAuth = FakeAuthRepository();
    fakeRepo = FakeTimetableRepository();
  });

  tearDown(() => fakeAuth.dispose());

  Future<void> pump(
    WidgetTester tester,
    Widget screen, {
    Set<String> permissions = _allCodes,
    bool dark = false,
    List<Override> extra = const [],
  }) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(
      overrides: [
        authRepositoryProvider.overrideWithValue(fakeAuth),
        currentTenantIdProvider.overrideWithValue('t1'),
        userPermissionsProvider.overrideWithValue(permissions),
        timetableRepositoryProvider.overrideWithValue(fakeRepo),
        ...extra,
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: dark ? ThemeMode.dark : ThemeMode.light,
          home: Scaffold(body: screen),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('class day view', () {
    testWidgets('periods, break, lesson render at 360px', (tester) async {
      await pump(tester, const TimetableScreen());
      expect(find.text('نظام الاوقات'), findsOneWidget);
      expect(find.text('پہلا پیریڈ'), findsOneWidget);
      expect(find.text('وقفہ'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('فقہ'), 200,
          scrollable: find.descendant(
              of: find.byType(ListView).first,
              matching: find.byType(Scrollable)));
      expect(find.text('فقہ'), findsOneWidget);
      expect(find.textContaining('استاد بلال'), findsOneWidget);
      // Today tab is marked.
      expect(find.textContaining('(آج)'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('no codes → honest no-access state', (tester) async {
      await pump(tester, const TimetableScreen(), permissions: {});
      expect(find.text('رسائی نہیں'), findsOneWidget);
      expect(find.text('پیریڈ ترتیب'), findsNothing);
    });

    testWidgets('view-only: no editor affordances', (tester) async {
      await pump(
        tester,
        const TimetableScreen(),
        permissions: {AppPermissions.viewTimetable},
      );
      await tester.scrollUntilVisible(find.text('فقہ'), 200,
          scrollable: find.descendant(
              of: find.byType(ListView).first,
              matching: find.byType(Scrollable)));
      expect(find.text('فقہ'), findsOneWidget);
      expect(find.text('پیریڈ ترتیب'), findsNothing);
      expect(find.text('دن نقل کریں'), findsNothing);
      expect(find.text('سبق شامل کرنے کے لیے چھوئیں'), findsNothing);
    });

    testWidgets('dark pump', (tester) async {
      await pump(tester, const TimetableScreen(), dark: true);
      await tester.scrollUntilVisible(find.text('فقہ'), 200,
          scrollable: find.descendant(
              of: find.byType(ListView).first,
              matching: find.byType(Scrollable)));
      expect(find.text('فقہ'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('cell editor', () {
    testWidgets('tap empty cell, pick subject, save', (tester) async {
      await pump(tester, const TimetableScreen());
      await tester.tap(find.text('سبق شامل کرنے کے لیے چھوئیں'));
      await tester.pumpAndSettle();
      expect(find.textContaining('پہلا پیریڈ'), findsWidgets);

      await tester.tap(find.text('حدیث').first);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('محفوظ کریں'));
      await tester.tap(find.text('محفوظ کریں'));
      await tester.pumpAndSettle();

      expect(fakeRepo.savedEntries, hasLength(1));
      expect(fakeRepo.savedEntries.single.subject, 'حدیث');
      expect(fakeRepo.savedEntries.single.periodId, 'p1');
      expect(fakeRepo.savedEntries.single.weekday, _today);
    });

    testWidgets('teacher clash surfaces named Urdu error, no save',
        (tester) async {
      await pump(tester, const TimetableScreen());
      await tester.tap(find.text('سبق شامل کرنے کے لیے چھوئیں'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('عربی').first);
      await tester.pumpAndSettle();
      // Teacher dropdown → استاد احمد (busy in جماعت دوم, same slot).
      await tester.ensureVisible(find.text('کوئی استاد مقرر نہیں'));
      await tester.tap(find.text('کوئی استاد مقرر نہیں'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('استاد احمد — استاد').last);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('محفوظ کریں'));
      await tester.tap(find.text('محفوظ کریں'));
      await tester.pumpAndSettle();

      expect(fakeRepo.savedEntries, isEmpty);
      expect(find.textContaining('جماعت دوم'), findsOneWidget);
    });
  });

  group('periods setup + copy day', () {
    testWidgets('periods list and add period', (tester) async {
      await pump(tester, const TimetableScreen());
      await tester.tap(find.text('پیریڈ ترتیب'));
      await tester.pumpAndSettle();
      expect(find.text('پیریڈ ترتیب دیں'), findsOneWidget);
      expect(find.textContaining('ناشتہ'), findsOneWidget);

      await tester.tap(find.text('نیا پیریڈ'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'تیسرا پیریڈ');
      await tester.tap(find.text('محفوظ کریں'));
      await tester.pumpAndSettle();
      expect(fakeRepo.savedPeriods, hasLength(1));
      expect(fakeRepo.savedPeriods.single.name, 'تیسرا پیریڈ');
    });

    testWidgets('copy day copies lessons to another weekday', (tester) async {
      await pump(tester, const TimetableScreen());
      await tester.scrollUntilVisible(find.text('دن نقل کریں'), 200,
          scrollable: find.descendant(
              of: find.byType(ListView).first,
              matching: find.byType(Scrollable)));
      // scrollUntilVisible can stop with the button centre just
      // below the viewport (CI 13 Dec: y=818 in an 800px view —
      // layout height shifts with the «ابھی جاری ہے» current-period
      // chip, i.e. time of day). ensureVisible fully reveals it
      // before the tap, on any weekday/time.
      await tester.ensureVisible(find.text('دن نقل کریں'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('دن نقل کریں'));
      await tester.pumpAndSettle();
      expect(find.text('کس دن پر نقل کریں؟'), findsOneWidget);
      await tester.tap(find.text('نقل کریں'));
      await tester.pumpAndSettle();
      expect(fakeRepo.savedEntries, hasLength(1));
      expect(fakeRepo.savedEntries.single.subject, 'فقہ');
      expect(fakeRepo.savedEntries.single.weekday, isNot(_today));
    });
  });

  group('my schedule', () {
    testWidgets('teacher sees own periods with class name', (tester) async {
      await pump(
        tester,
        const TimetableScreen(),
        permissions: {AppPermissions.viewTimetable},
        extra: [
          myTimetableProvider.overrideWith(
            (ref) async => (
              periods: FakeTimetableRepository._periods,
              entries: [
                TimetableEntry(
                  id: 'e1',
                  tenantId: 't1',
                  classId: 'c1',
                  periodId: 'p3',
                  weekday: _today,
                  subject: 'فقہ',
                  teacherId: 'st2',
                ),
              ],
              classNames: {'c1': 'جماعت اول'},
              hasStaffLink: true,
            ),
          ),
        ],
      );
      await tester.tap(find.text('میرا شیڈول'));
      await tester.pumpAndSettle();
      expect(find.text('فقہ'), findsOneWidget);
      expect(find.textContaining('جماعت اول'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('no staff link → honest empty state', (tester) async {
      await pump(
        tester,
        const TimetableScreen(),
        permissions: {AppPermissions.viewTimetable},
        extra: [
          myTimetableProvider.overrideWith(
            (ref) async => (
              periods: const <TimetablePeriod>[],
              entries: const <TimetableEntry>[],
              classNames: const <String, String>{},
              hasStaffLink: false,
            ),
          ),
        ],
      );
      await tester.tap(find.text('میرا شیڈول'));
      await tester.pumpAndSettle();
      expect(find.text('عملے کا ریکارڈ منسلک نہیں'), findsOneWidget);
    });
  });

  group('parent portal tab', () {
    testWidgets('child class timetable renders read-only', (tester) async {
      const child = Student(
        id: 's1',
        tenantId: 't1',
        rollNo: '101',
        name: 'احمد علی',
        fatherName: 'محمد علی',
        darjaId: 'd1',
        darjaName: 'درجہ اول',
        classId: 'c1',
        className: 'جماعت اول',
      );
      await pump(
        tester,
        const ParentChildScreen(childId: 's1'),
        permissions: {AppPermissions.viewAnnouncements},
        extra: [
          parentChildIdsProvider.overrideWith((ref) async => ['s1']),
          parentChildrenProvider.overrideWith((ref) async => [child]),
          parentTimetableProvider.overrideWith(
            (ref, args) async => (
              periods: FakeTimetableRepository._periods,
              entries: [
                TimetableEntry(
                  id: 'e1',
                  tenantId: 't1',
                  classId: 'c1',
                  periodId: 'p3',
                  weekday: _today,
                  subject: 'فقہ',
                  teacherName: 'استاد بلال',
                ),
              ],
            ),
          ),
        ],
      );
      await tester.ensureVisible(find.text('نظام الاوقات'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('نظام الاوقات'));
      await tester.pumpAndSettle();
      expect(find.text('فقہ'), findsOneWidget);
      expect(find.text('وقفہ'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
