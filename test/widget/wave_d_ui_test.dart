/// Wave D (UI/UX + PERF lows) regression tests: feedback reading time
/// + live region, 44dp chip/tile targets, semantics single-announce,
/// table scroll hint, calendar inline-form dirty registry.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:madrasa_360/core/constants/app_colors.dart';
import 'package:madrasa_360/core/constants/app_permissions.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/design/m360.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/data/models/academic_calendar.dart';
import 'package:madrasa_360/data/repositories/academic_calendar_repository.dart';
import 'package:madrasa_360/presentation/screens/calendar/academic_calendar_screen.dart';
import 'package:madrasa_360/providers/academic_calendar_provider.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'fake_auth_repository.dart';

class _FakeCalendarRepo implements IAcademicCalendarRepository {
  _FakeCalendarRepo(this.calendar);
  AcademicCalendar calendar;
  final List<String> calls = [];

  @override
  Future<AcademicCalendar> loadCalendar({required String tenantId}) async =>
      calendar;
  @override
  Future<AttendanceTiming> createTiming(AttendanceTiming timing) async =>
      timing;
  @override
  Future<void> updateTiming(AttendanceTiming timing) async {}
  @override
  Future<void> reorderTimings(
      {required String tenantId,
      required List<String> orderedTimingIds}) async {}
  @override
  Future<void> deleteTiming(
      {required String tenantId, required String id}) async {}
  @override
  Future<AcademicHoliday> upsertHoliday(AcademicHoliday holiday) async {
    calls.add('holiday:${holiday.titleUrdu}');
    calendar = AcademicCalendar(
      tenantId: calendar.tenantId,
      timings: calendar.timings,
      holidays: [...calendar.holidays, holiday],
      settings: calendar.settings,
    );
    return holiday;
  }

  @override
  Future<void> deleteHoliday(
      {required String tenantId, required String id}) async {}
  @override
  Future<void> saveSettings(TenantCalendarSettings settings) async {
    calls.add('settings:${settings.sessionName}');
    calendar = AcademicCalendar(
      tenantId: calendar.tenantId,
      timings: calendar.timings,
      holidays: calendar.holidays,
      settings: settings,
    );
  }

  @override
  Future<List<CalendarClassRef>> listClasses(
          {required String tenantId}) async =>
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

  Future<void> pump360(
    WidgetTester tester,
    Widget child, {
    bool dark = false,
  }) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        home: Scaffold(body: child),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('feedback reading time', () {
    test('short message keeps floor, long Urdu gets more, capped', () {
      expect(m360FeedbackDuration('محفوظ ہو گیا'), const Duration(seconds: 3));
      expect(m360FeedbackDuration('خرابی', isError: true),
          const Duration(seconds: 4));
      const long = 'یہ ایک لمبا پیغام ہے جو پڑھنے میں وقت لیتا ہے اور '
          'پرانے تین سیکنڈ میں ختم ہو جاتا تھا';
      expect(m360FeedbackDuration(long).inSeconds, greaterThan(4));
      expect(m360FeedbackDuration('ا' * 500).inSeconds, lessThanOrEqualTo(10));
    });

    testWidgets('snackbar is a live region with reading-time duration',
        (tester) async {
      const message = 'یہ ایک لمبا اردو پیغام ہے جسے پڑھنے کے لیے '
          'زیادہ وقت درکار ہے تاکہ صارف اسے مکمل پڑھ سکے';
      await pump360(
        tester,
        Builder(
          builder: (context) => M360PrimaryButton(
            label: 'دکھائیں',
            onPressed: () => showM360SnackBar(context, message),
          ),
        ),
      );
      await tester.tap(find.text('دکھائیں'));
      await tester.pump();
      final bar = tester.widget<SnackBar>(find.byType(SnackBar));
      expect(bar.duration, m360FeedbackDuration(message));
      expect(bar.duration.inSeconds, greaterThan(3));
      final liveRegions = tester
          .widgetList<Semantics>(find.descendant(
            of: find.byType(SnackBar),
            matching: find.byType(Semantics),
          ))
          .where((s) => s.properties.liveRegion == true);
      expect(liveRegions, isNotEmpty);
      await tester.pump(const Duration(seconds: 11));
    });
  });

  group('tap targets', () {
    for (final dark in [false, true]) {
      testWidgets('chip + dense tile >= 44dp (dark=$dark, 360px)',
          (tester) async {
        await pump360(
          tester,
          Column(
            children: [
              ChoiceChip(
                label: const Text('تمام'),
                selected: true,
                onSelected: (_) {},
              ),
              const ListTile(dense: true, title: Text('طالب علم')),
            ],
          ),
          dark: dark,
        );
        expect(tester.getSize(find.byType(ChoiceChip)).height,
            greaterThanOrEqualTo(44));
        expect(tester.getSize(find.byType(ListTile)).height,
            greaterThanOrEqualTo(44));
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('semantics single-announce', () {
    testWidgets('button label announced once', (tester) async {
      final handle = tester.ensureSemantics();
      await pump360(
        tester,
        M360PrimaryButton(label: 'محفوظ کریں', onPressed: () {}),
      );
      expect(find.bySemanticsLabel('محفوظ کریں'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('icon button tooltip announced once', (tester) async {
      final handle = tester.ensureSemantics();
      await pump360(
        tester,
        M360IconButton(
          icon: Icons.refresh,
          tooltip: 'تازہ کریں',
          onPressed: () {},
        ),
      );
      expect(find.bySemanticsLabel('تازہ کریں'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('badge + status chip announced once', (tester) async {
      final handle = tester.ensureSemantics();
      await pump360(
        tester,
        const Column(
          children: [
            M360Badge.custom(label: 'فعال', color: AppColors.success),
            M360StatusChip(status: M360Status.paid),
          ],
        ),
      );
      expect(find.bySemanticsLabel('فعال'), findsOneWidget);
      expect(find.bySemanticsLabel('حالت: ادا شدہ'), findsOneWidget);
      handle.dispose();
    });
  });

  group('table scroll hint', () {
    testWidgets('wide table with many columns shows hint', (tester) async {
      tester.view.physicalSize = const Size(800, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: M360ResponsiveTable<String>(
              columns: [
                for (var i = 0; i < 10; i++)
                  M360TableColumn(
                    title: 'کالم نمبر $i لمبا عنوان',
                    value: (r) => 'قدر $i $r',
                  ),
              ],
              rows: const ['الف'],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(M360HScrollHint), findsOneWidget);
      expect(find.textContaining('کھسکائیں'), findsOneWidget);
    });

    testWidgets('360px card fallback shows no hint, no overflow',
        (tester) async {
      await pump360(
        tester,
        M360ResponsiveTable<String>(
          columns: [
            M360TableColumn(title: 'نام', value: (r) => r),
            M360TableColumn(title: 'درجہ', value: (r) => 'اول'),
          ],
          rows: const ['احمد'],
        ),
      );
      expect(find.byType(M360HScrollHint), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('calendar inline-form dirty registry (UI-H4 remainder)', () {
    late FakeAuthRepository fakeAuth;
    setUp(() {
      fakeAuth = FakeAuthRepository();
      M360DirtyRegistry.clearForTest();
    });
    tearDown(() {
      fakeAuth.dispose();
      M360DirtyRegistry.clearForTest();
    });

    Future<_FakeCalendarRepo> pumpCalendar(WidgetTester tester,
        {bool dark = false}) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final repo = _FakeCalendarRepo(
        const AcademicCalendar(
          tenantId: 't1',
          timings: [
            AttendanceTiming(
                id: 'd', tenantId: 't1', nameUrdu: 'روزانہ', isDefault: true),
          ],
          holidays: [],
          settings: TenantCalendarSettings(tenantId: 't1'),
        ),
      );
      final container = ProviderContainer(overrides: [
        authRepositoryProvider.overrideWithValue(fakeAuth),
        currentTenantIdProvider.overrideWithValue('t1'),
        userPermissionsProvider
            .overrideWithValue({AppPermissions.manageCalendar}),
        academicCalendarRepositoryProvider.overrideWithValue(repo),
      ]);
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            darkTheme: AppTheme.darkTheme,
            themeMode: dark ? ThemeMode.dark : ThemeMode.light,
            home: const Scaffold(body: AcademicCalendarScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return repo;
    }

    testWidgets('typing holiday title registers dirty; discard clears',
        (tester) async {
      await pumpCalendar(tester);
      expect(M360DirtyRegistry.hasDirty(), isFalse);

      final titleField = find.byType(TextField).first;
      await tester.scrollUntilVisible(
        find.textContaining('عنوان (مثلاً'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.enterText(titleField, 'عید الفطر');
      await tester.pump();
      expect(M360DirtyRegistry.hasDirty(), isTrue);

      // Shell destination switch asks; choosing discard clears edits.
      final context = tester.element(find.byType(AcademicCalendarScreen));
      final leave = M360DirtyRegistry.confirmLeave(context);
      await tester.pumpAndSettle();
      expect(find.text('تبدیلیاں محفوظ نہیں ہوئیں'), findsOneWidget);
      await tester.tap(find.text('تبدیلیاں چھوڑ دیں'));
      await tester.pumpAndSettle();
      expect(await leave, isTrue);
      expect(M360DirtyRegistry.hasDirty(), isFalse);
    });

    testWidgets('session edit dirty; saved holiday does not prompt (dark)',
        (tester) async {
      final repo = await pumpCalendar(tester, dark: true);
      final titleField = find.byType(TextField).first;
      await tester.scrollUntilVisible(
        find.textContaining('عنوان (مثلاً'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.enterText(titleField, 'یومِ آزادی');
      await tester.pump();
      expect(M360DirtyRegistry.hasDirty(), isTrue);

      final addButton = find.text('چھٹی / خاص دن شامل کریں');
      await tester.ensureVisible(addButton);
      await tester.pumpAndSettle();
      await tester.tap(addButton);
      await tester.pumpAndSettle();
      expect(repo.calls, contains('holiday:یومِ آزادی'));
      expect(M360DirtyRegistry.hasDirty(), isFalse);
      expect(tester.takeException(), isNull);
    });
  });
}
