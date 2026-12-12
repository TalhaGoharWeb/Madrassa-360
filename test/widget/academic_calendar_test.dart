/// Phase 13c widget tests: timing selector only when >1 timing,
/// holiday closed state instead of absent-marking, who-didn't-mark
/// grid, calendar management basics (preset add, weekly-off toggle,
/// holiday add) — 360px and dark-mode pumps.
///
/// Data comes from fakes via provider overrides; the real screens,
/// providers and permission gates run.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:madrasa_360/core/constants/app_permissions.dart';
import 'package:madrasa_360/core/design/m360.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/sync/sync_providers.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/data/models/academic_calendar.dart';
import 'package:madrasa_360/data/models/attendance_record.dart';
import 'package:madrasa_360/data/models/attendance_status.dart';
import 'package:madrasa_360/data/repositories/academic_calendar_repository.dart';
import 'package:madrasa_360/presentation/screens/calendar/academic_calendar_screen.dart';
import 'package:madrasa_360/presentation/screens/calendar/who_didnt_mark_screen.dart';
import 'package:madrasa_360/presentation/screens/teacher/attendance_screen.dart';
import 'package:madrasa_360/providers/academic_calendar_provider.dart';
import 'package:madrasa_360/providers/attendance_provider.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/teacher_portal_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'fake_auth_repository.dart';

const _defaultTiming = AttendanceTiming(
  id: 'timing-default',
  tenantId: 't1',
  nameUrdu: 'روزانہ',
  isDefault: true,
);
const _fajr = AttendanceTiming(
  id: 'timing-fajr',
  tenantId: 't1',
  nameUrdu: 'فجر',
  sortOrder: 1,
);
const _asr = AttendanceTiming(
  id: 'timing-asr',
  tenantId: 't1',
  nameUrdu: 'عصر',
  sortOrder: 2,
);

AcademicCalendar _calendar({
  List<AttendanceTiming> timings = const [_defaultTiming],
  List<AcademicHoliday> holidays = const [],
  Set<int> weeklyOff = const {},
}) {
  return AcademicCalendar(
    tenantId: 't1',
    timings: timings,
    holidays: holidays,
    settings: TenantCalendarSettings(tenantId: 't1', weeklyOffDays: weeklyOff),
  );
}

/// In-memory calendar repository for management-screen tests.
class FakeCalendarRepository implements IAcademicCalendarRepository {
  FakeCalendarRepository(this.calendar);

  AcademicCalendar calendar;
  final List<String> calls = [];

  @override
  Future<AcademicCalendar> loadCalendar({required String tenantId}) async =>
      calendar;

  @override
  Future<AttendanceTiming> createTiming(AttendanceTiming timing) async {
    calls.add('create:${timing.nameUrdu}');
    final created = AttendanceTiming(
      id: 'timing-${timing.nameUrdu}',
      tenantId: timing.tenantId,
      nameUrdu: timing.nameUrdu,
      nameEn: timing.nameEn,
      sortOrder: timing.sortOrder,
    );
    calendar = AcademicCalendar(
      tenantId: calendar.tenantId,
      timings: [...calendar.timings, created],
      holidays: calendar.holidays,
      settings: calendar.settings,
    );
    return created;
  }

  @override
  Future<void> updateTiming(AttendanceTiming timing) async {
    calls.add('update:${timing.id}:${timing.isActive}');
    calendar = AcademicCalendar(
      tenantId: calendar.tenantId,
      timings: [
        for (final t in calendar.timings) t.id == timing.id ? timing : t,
      ],
      holidays: calendar.holidays,
      settings: calendar.settings,
    );
  }

  @override
  Future<void> reorderTimings({
    required String tenantId,
    required List<String> orderedTimingIds,
  }) async {
    calls.add('reorder:${orderedTimingIds.join(',')}');
  }

  @override
  Future<void> deleteTiming({
    required String tenantId,
    required String id,
  }) async {
    calls.add('deleteTiming:$id');
  }

  @override
  Future<AcademicHoliday> upsertHoliday(AcademicHoliday holiday) async {
    calls.add('holiday:${holiday.titleUrdu}:${holiday.kind.code}');
    final saved = AcademicHoliday(
      id: 'h-${holiday.titleUrdu}',
      tenantId: holiday.tenantId,
      date: holiday.date,
      titleUrdu: holiday.titleUrdu,
      kind: holiday.kind,
    );
    calendar = AcademicCalendar(
      tenantId: calendar.tenantId,
      timings: calendar.timings,
      holidays: [...calendar.holidays, saved],
      settings: calendar.settings,
    );
    return saved;
  }

  @override
  Future<void> deleteHoliday({
    required String tenantId,
    required String id,
  }) async {
    calls.add('deleteHoliday:$id');
  }

  @override
  Future<void> saveSettings(TenantCalendarSettings settings) async {
    calls.add('settings:${settings.weeklyOffDays}');
    calendar = AcademicCalendar(
      tenantId: calendar.tenantId,
      timings: calendar.timings,
      holidays: calendar.holidays,
      settings: settings,
    );
  }

  @override
  Future<List<CalendarClassRef>> listClasses({
    required String tenantId,
  }) async =>
      const [];

  @override
  Future<Map<String, String>> markerNames(List<String> userIds) async =>
      const {};
}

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
  setUp(() => fakeAuth = FakeAuthRepository());
  tearDown(() => fakeAuth.dispose());

  Future<void> pump(
    WidgetTester tester, {
    required Widget home,
    required List<Override> overrides,
    bool dark = false,
    Size size = const Size(360, 800),
    bool withBottomNav = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(overrides: overrides);
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: dark ? ThemeMode.dark : ThemeMode.light,
          home: Scaffold(
            body: home,
            // Simulate the shell bottom navigation bar so the roster
            // viewport assertion matches the real phone layout.
            bottomNavigationBar:
                withBottomNav ? const SizedBox(height: 64) : null,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  List<AttendanceRecord> roster() => [
        for (var i = 1; i <= 4; i++)
          AttendanceRecord(
            tenantId: 't1',
            studentId: 's$i',
            studentName: i == 1 ? 'احمد علی' : 'طالب علم $i',
            studentRollNo: '10$i',
            classId: 'c1',
            teacherId: 'teacher-1',
            date: '2026-12-10',
            status: AttendanceStatus.present,
          ),
      ];

  List<Override> attendanceOverrides(
    AcademicCalendar calendar, {
    void Function(AttendanceParams)? onParams,
    Set<String> permissions = const {
      AppPermissions.viewAttendance,
      AppPermissions.markAttendance,
    },
  }) {
    return [
      authRepositoryProvider.overrideWithValue(fakeAuth),
      currentTenantIdProvider.overrideWithValue('t1'),
      userPermissionsProvider.overrideWithValue(permissions),
      teacherAssignedClassesProvider.overrideWith(
        (ref) async => const [AssignedClass(id: 'c1', name: 'جماعت اول')],
      ),
      academicCalendarProvider.overrideWith((ref) async => calendar),
      classAttendanceProvider.overrideWith((ref, params) async {
        onParams?.call(params);
        return roster();
      }),
      pendingSyncCountProvider.overrideWith((ref) => Stream.value(0)),
    ];
  }

  group('attendance screen timings', () {
    testWidgets('single timing: no selector (legacy screen unchanged)',
        (tester) async {
      await pump(
        tester,
        home: const AttendanceScreen(),
        overrides: attendanceOverrides(_calendar()),
      );
      expect(find.text('روزانہ'), findsNothing);
      expect(find.text('احمد علی'), findsOneWidget);
    });

    testWidgets('multiple timings: chips appear and switch the register',
        (tester) async {
      final seen = <AttendanceParams>[];
      await pump(
        tester,
        home: const AttendanceScreen(),
        overrides: attendanceOverrides(
          _calendar(timings: const [_defaultTiming, _fajr, _asr]),
          onParams: seen.add,
        ),
      );
      expect(find.text('فجر'), findsOneWidget);
      expect(find.text('عصر'), findsOneWidget);
      expect(seen.last.timing?.id, 'timing-default');

      await tester.ensureVisible(find.text('عصر'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('عصر'));
      await tester.pumpAndSettle();
      expect(seen.last.timing?.id, 'timing-asr');
    });

    testWidgets('holiday today: closed state, no save bar', (tester) async {
      final today = DateTime.now();
      await pump(
        tester,
        home: const AttendanceScreen(),
        overrides: attendanceOverrides(_calendar(holidays: [
          AcademicHoliday(
            id: 'h1',
            tenantId: 't1',
            date: DateTime(today.year, today.month, today.day),
            titleUrdu: 'عید الفطر',
            kind: HolidayKind.eid,
          ),
        ])),
      );
      expect(find.textContaining('آج چھٹی ہے — عید الفطر'), findsOneWidget);
      expect(find.text('حاضری محفوظ کریں'), findsNothing);
    });

    testWidgets('weekly-off today: closed state (dark, 360px)', (tester) async {
      await pump(
        tester,
        dark: true,
        home: const AttendanceScreen(),
        overrides: attendanceOverrides(
          _calendar(weeklyOff: {DateTime.now().weekday}),
        ),
      );
      expect(find.textContaining('ہفتہ وار چھٹی'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    // Owner video 12 Dec: pinned control stacks left a ~60px roster
    // sliver. The control stack now scrolls with the roster; only
    // the sticky save bar is pinned.
    testWidgets('roster viewport at 360x740 shows two full cards',
        (tester) async {
      await pump(
        tester,
        size: const Size(360, 740),
        withBottomNav: true,
        home: const AttendanceScreen(),
        overrides: attendanceOverrides(
          _calendar(timings: const [_defaultTiming, _fajr, _asr]),
          permissions: const {
            AppPermissions.viewAttendance,
            AppPermissions.markAttendance,
            AppPermissions.manageCalendar,
          },
        ),
      );
      final scrollRect =
          tester.getRect(find.byKey(const ValueKey('attendance-scroll')));
      expect(scrollRect.height, greaterThanOrEqualTo(300),
          reason: 'roster scroll viewport must not collapse to a sliver');
      for (final name in ['احمد علی', 'طالب علم 2']) {
        final cardRect = tester.getRect(find.ancestor(
          of: find.text(name),
          matching: find.byType(M360Card),
        ));
        expect(cardRect.top, greaterThanOrEqualTo(scrollRect.top),
            reason: '$name card top must be inside the viewport');
        expect(cardRect.bottom, lessThanOrEqualTo(scrollRect.bottom),
            reason: '$name card must be FULLY visible initially');
      }
    });

    testWidgets('entry points gated by permission', (tester) async {
      await pump(
        tester,
        home: const AttendanceScreen(),
        overrides: attendanceOverrides(
          _calendar(),
          permissions: const {
            AppPermissions.viewAttendance,
            AppPermissions.markAttendance,
            AppPermissions.manageCalendar,
          },
        ),
      );
      expect(find.byTooltip('کس نے حاضری نہیں لگائی'), findsOneWidget);
      expect(find.byTooltip('تعلیمی کیلنڈر'), findsOneWidget);
    });
  });

  group('who-didnt-mark grid', () {
    testWidgets('marked/unmarked per class × timing with marker name',
        (tester) async {
      final calendar = _calendar(timings: const [_defaultTiming, _fajr]);
      await pump(
        tester,
        home: const WhoDidntMarkScreen(),
        overrides: [
          authRepositoryProvider.overrideWithValue(fakeAuth),
          currentTenantIdProvider.overrideWithValue('t1'),
          userPermissionsProvider
              .overrideWithValue({AppPermissions.viewAttendance}),
          whoDidntMarkProvider.overrideWith((ref, date) async {
            return (
              calendar: calendar,
              dayState: calendar.dayState(date),
              rows: computeWhoDidntMark(
                classes: const [
                  CalendarClassRef(
                      id: 'c1',
                      name: 'اول',
                      darjaName: 'حفظ',
                      studentCount: 10),
                ],
                activeTimings: calendar.activeTimings,
                summaries: const [
                  RegisterSummary(
                    classId: 'c1',
                    timingId: 'timing-fajr',
                    markedCount: 10,
                    presentCount: 9,
                    absentCount: 1,
                    teacherId: 'u1',
                  ),
                ],
                markerNames: const {'u1': 'استاد احمد'},
              ),
            );
          }),
        ],
      );
      expect(find.textContaining('فجر — حاضری لگ گئی'), findsOneWidget);
      expect(find.textContaining('روزانہ — حاضری نہیں لگائی'), findsOneWidget);
      expect(find.textContaining('لگانے والے: استاد احمد'), findsOneWidget);
      expect(find.textContaining('1 از 2'), findsOneWidget);
    });

    testWidgets('no attendance.view: honest no-access state', (tester) async {
      await pump(
        tester,
        home: const WhoDidntMarkScreen(),
        overrides: [
          authRepositoryProvider.overrideWithValue(fakeAuth),
          currentTenantIdProvider.overrideWithValue('t1'),
          userPermissionsProvider.overrideWithValue(<String>{}),
        ],
      );
      expect(find.text('رسائی نہیں'), findsOneWidget);
    });
  });

  group('calendar management', () {
    Future<FakeCalendarRepository> pumpManage(
      WidgetTester tester, {
      bool dark = false,
      Set<String> permissions = const {AppPermissions.manageCalendar},
    }) async {
      final fake = FakeCalendarRepository(_calendar());
      await pump(
        tester,
        dark: dark,
        home: const AcademicCalendarScreen(),
        overrides: [
          authRepositoryProvider.overrideWithValue(fakeAuth),
          currentTenantIdProvider.overrideWithValue('t1'),
          userPermissionsProvider.overrideWithValue(permissions),
          academicCalendarRepositoryProvider.overrideWithValue(fake),
        ],
      );
      return fake;
    }

    testWidgets('preset tap adds a timing; weekly-off toggle saves',
        (tester) async {
      final fake = await pumpManage(tester);
      expect(find.text('حاضری کے اوقات'), findsOneWidget);

      await tester.tap(find.text('عصر').first);
      await tester.pumpAndSettle();
      expect(fake.calls, contains('create:عصر'));
      // The new timing now lists as a row too.
      expect(find.text('عصر'), findsWidgets);

      // Let the success SnackBar clear so it cannot cover the chip.
      await tester.pump(const Duration(seconds: 5));
      await tester.scrollUntilVisible(find.text('جمعہ'), 200,
          scrollable: find.byType(Scrollable).first);
      await tester.ensureVisible(find.text('جمعہ'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('جمعہ'));
      await tester.pumpAndSettle();
      expect(fake.calls, contains('settings:{5}'));
    });

    testWidgets('holiday add flows through the repository', (tester) async {
      final fake = await pumpManage(tester);
      await tester.scrollUntilVisible(
          find.text('عنوان (مثلاً: عید الفطر)'), 200,
          scrollable: find.byType(Scrollable).first);
      await tester.enterText(find.byType(TextFormField).first, 'عید الاضحیٰ');
      await tester.scrollUntilVisible(find.text('چھٹی / خاص دن شامل کریں'), 200,
          scrollable: find.byType(Scrollable).first);
      await tester.tap(find.text('چھٹی / خاص دن شامل کریں'));
      await tester.pumpAndSettle();
      expect(fake.calls, contains('holiday:عید الاضحیٰ:holiday'));
    });

    testWidgets('no calendar.manage: honest no-access state (dark)',
        (tester) async {
      await pumpManage(tester, dark: true, permissions: const {});
      expect(find.text('رسائی نہیں'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
