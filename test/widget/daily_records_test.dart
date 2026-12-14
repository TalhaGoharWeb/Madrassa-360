/// حفظ، نماز اور تربیت — ویجٹ ٹیسٹ
/// Daily-records widget tests (Phase 13a): hub permission gating,
/// hifz entry + save at 360px, namaz marking + bulk save, tarbiyat
/// entry, 30-para tracker rendering, dark-mode pumps.
///
/// Data comes from a fake repository (in-memory) via provider
/// override; the real screens, providers and permission gates run.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:madrasa_360/core/constants/app_permissions.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/data/models/daily_records.dart';
import 'package:madrasa_360/data/repositories/daily_records_repository.dart';
import 'package:madrasa_360/presentation/screens/daily_records/daily_record_widgets.dart';
import 'package:madrasa_360/presentation/screens/daily_records/hifz_screen.dart';
import 'package:madrasa_360/presentation/screens/daily_records/hifz_tarbiyat_hub_screen.dart';
import 'package:madrasa_360/presentation/screens/daily_records/namaz_screen.dart';
import 'package:madrasa_360/presentation/screens/daily_records/tarbiyat_screen.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/daily_records_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'fake_auth_repository.dart';

class FakeDailyRecordsRepository implements IDailyRecordsRepository {
  final List<HifzDailyRecord> savedHifz = [];
  final List<NamazDailyRecord> savedNamaz = [];
  final List<TarbiyatDailyRecord> savedTarbiyat = [];
  final List<StudentHifzProgress> savedProgress = [];

  static const _students = [
    RecordStudent(id: 's1', name: 'احمد علی', rollNo: '101', classId: 'c1'),
    RecordStudent(id: 's2', name: 'بلال احمد', rollNo: '102', classId: 'c1'),
  ];

  @override
  Future<List<RecordClass>> listClasses({required String tenantId}) async =>
      const [RecordClass(id: 'c1', name: 'حفظ اول', darjaName: 'حفظ')];

  @override
  Future<List<RecordStudent>> listStudents({
    required String tenantId,
    required String classId,
  }) async =>
      _students;

  @override
  Future<Map<String, HifzDailyRecord>> hifzRecordsForDate({
    required String tenantId,
    required List<String> studentIds,
    required DateTime date,
  }) async =>
      {
        for (final r in savedHifz)
          if (r.recordDate == recordDateStr(date)) r.studentId: r,
      };

  @override
  Future<void> saveHifzRecord(HifzDailyRecord record) async {
    savedHifz.removeWhere((r) =>
        r.studentId == record.studentId && r.recordDate == record.recordDate);
    savedHifz.add(record);
  }

  @override
  Future<List<HifzDailyRecord>> hifzHistory({
    required String tenantId,
    required String studentId,
    int limit = 30,
  }) async =>
      savedHifz.where((r) => r.studentId == studentId).toList();

  @override
  Future<StudentHifzProgress?> hifzProgress({
    required String tenantId,
    required String studentId,
  }) async =>
      const StudentHifzProgress(
        tenantId: 't1',
        studentId: 's1',
        currentPara: 11,
        completedParas: 10,
      );

  @override
  Future<Map<String, StudentHifzProgress>> hifzProgressForStudents({
    required String tenantId,
    required List<String> studentIds,
  }) async =>
      const {};

  @override
  Future<void> saveHifzProgress(StudentHifzProgress progress) async {
    savedProgress.add(progress);
  }

  @override
  Future<Map<String, NamazDailyRecord>> namazRecordsForDate({
    required String tenantId,
    required List<String> studentIds,
    required DateTime date,
  }) async =>
      {
        for (final r in savedNamaz)
          if (r.recordDate == recordDateStr(date)) r.studentId: r,
      };

  @override
  Future<void> saveNamazRecords(List<NamazDailyRecord> records) async {
    for (final record in records) {
      savedNamaz.removeWhere((r) =>
          r.studentId == record.studentId && r.recordDate == record.recordDate);
      savedNamaz.add(record);
    }
  }

  @override
  Future<List<NamazDailyRecord>> namazRecentForStudents({
    required String tenantId,
    required List<String> studentIds,
    int limit = 14,
  }) async =>
      const [];

  @override
  Future<List<HifzDailyRecord>> hifzRecentForStudents({
    required String tenantId,
    required List<String> studentIds,
    int limit = 14,
  }) async =>
      const [];

  @override
  Future<List<TarbiyatDailyRecord>> tarbiyatRecentForStudents({
    required String tenantId,
    required List<String> studentIds,
    int limit = 14,
  }) async =>
      const [];

  @override
  Future<Map<String, TarbiyatDailyRecord>> tarbiyatRecordsForDate({
    required String tenantId,
    required List<String> studentIds,
    required DateTime date,
  }) async =>
      {
        for (final r in savedTarbiyat)
          if (r.recordDate == recordDateStr(date)) r.studentId: r,
      };

  @override
  Future<void> saveTarbiyatRecord(TarbiyatDailyRecord record) async {
    savedTarbiyat.removeWhere((r) =>
        r.studentId == record.studentId && r.recordDate == record.recordDate);
    savedTarbiyat.add(record);
  }
}

const _allCodes = {
  AppPermissions.viewHifz,
  AppPermissions.recordHifz,
  AppPermissions.viewNamaz,
  AppPermissions.recordNamaz,
  AppPermissions.viewTarbiyat,
  AppPermissions.recordTarbiyat,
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
  late FakeDailyRecordsRepository fakeRepo;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    fakeAuth = FakeAuthRepository();
    fakeRepo = FakeDailyRecordsRepository();
  });

  tearDown(() => fakeAuth.dispose());

  Future<void> pump(
    WidgetTester tester,
    Widget screen, {
    Set<String> permissions = _allCodes,
    bool dark = false,
    Size size = const Size(360, 800),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(
      overrides: [
        authRepositoryProvider.overrideWithValue(fakeAuth),
        currentTenantIdProvider.overrideWithValue('t1'),
        userPermissionsProvider.overrideWithValue(permissions),
        dailyRecordsRepositoryProvider.overrideWithValue(fakeRepo),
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

  group('hub gating', () {
    testWidgets('all three cards with all codes', (tester) async {
      await pump(tester, const HifzTarbiyatHubScreen());
      expect(find.text('حفظ و ناظرہ'), findsOneWidget);
      expect(find.text('نماز'), findsOneWidget);
      expect(find.text('تربیت'), findsOneWidget);
    });

    testWidgets('only hifz card with hifz codes only', (tester) async {
      await pump(
        tester,
        const HifzTarbiyatHubScreen(),
        permissions: {AppPermissions.viewHifz, AppPermissions.recordHifz},
      );
      expect(find.text('حفظ و ناظرہ'), findsOneWidget);
      expect(find.text('نماز'), findsNothing);
      expect(find.text('تربیت'), findsNothing);
    });

    testWidgets('no codes → honest no-access state', (tester) async {
      await pump(tester, const HifzTarbiyatHubScreen(), permissions: {});
      expect(find.text('رسائی نہیں'), findsOneWidget);
      expect(find.text('حفظ و ناظرہ'), findsNothing);
    });
  });

  group('hifz entry', () {
    testWidgets('roster shows recorded count; entry form saves at 360px',
        (tester) async {
      await pump(tester, const HifzScreen());
      expect(find.text('احمد علی'), findsOneWidget);
      expect(find.text('درج شدہ: 0 از 2'), findsOneWidget);

      await tester.tap(find.text('احمد علی'));
      await tester.pumpAndSettle();

      // Entry form renders; tracker is below the fold — scroll to it.
      expect(find.text('آج کا سبق'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('30 پاروں کی پیش رفت'), 200,
          scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      expect(find.text('30 پاروں کی پیش رفت'), findsOneWidget);
      expect(find.textContaining('مکمل پارے: 10 از 30'), findsOneWidget);
      // Back to the top for the entry fields.
      await tester.drag(find.byType(ListView).last, const Offset(0, 900));
      await tester.pumpAndSettle();

      // Fill sabaq para (first number field) and pick a grade.
      final fields = find.byType(TextField);
      await tester.enterText(fields.first, '11');
      await tester.ensureVisible(find.text('ممتاز').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('ممتاز').first);
      await tester.pumpAndSettle();

      await tester.tap(find.text('ریکارڈ محفوظ کریں'));
      await tester.pumpAndSettle();

      expect(fakeRepo.savedHifz, hasLength(1));
      expect(fakeRepo.savedHifz.single.studentId, 's1');
      expect(fakeRepo.savedHifz.single.sabaqPara, 11);
      expect(fakeRepo.savedHifz.single.sabaqGrade, HifzGrade.excellent);
      // Back on the roster, count updated.
      expect(find.text('درج شدہ: 1 از 2'), findsOneWidget);
    });

    testWidgets('para tracker grid shows 30 cells', (tester) async {
      await pump(
        tester,
        const ParaTrackerGrid(completedParas: 10, currentPara: 11),
      );
      for (var para = 1; para <= 30; para++) {
        expect(find.text('$para'), findsOneWidget, reason: 'para $para');
      }
      expect(find.byIcon(Icons.check_circle), findsNWidgets(10));
      expect(find.byIcon(Icons.play_circle_outline), findsOneWidget);
    });
  });

  group('namaz marking', () {
    testWidgets('bulk mark whole class, then save', (tester) async {
      await pump(tester, const NamazScreen());
      expect(find.text('احمد علی'), findsOneWidget);
      expect(find.text('فجر'), findsOneWidget);

      // Bulk: سب کو مسجد (first bulk button).
      await tester.tap(find.text('مسجد').first);
      await tester.pumpAndSettle();
      expect(find.text('ریکارڈ محفوظ کریں (2 طلبہ)'), findsOneWidget);

      await tester.tap(find.text('ریکارڈ محفوظ کریں (2 طلبہ)'));
      await tester.pumpAndSettle();

      expect(fakeRepo.savedNamaz, hasLength(2));
      expect(
        fakeRepo.savedNamaz
            .every((r) => r.statusOf(Prayer.fajr) == NamazStatus.masjid),
        isTrue,
      );
    });

    testWidgets('per-student chip marks only that student', (tester) async {
      await pump(tester, const NamazScreen(), size: const Size(360, 1000));
      // Chips: bulk row first (4), then student 1's four status chips.
      final qadaChips = find.text('قضا');
      await tester.tap(qadaChips.at(1)); // first student's قضا chip
      await tester.pumpAndSettle();
      expect(find.text('ریکارڈ محفوظ کریں (1 طلبہ)'), findsOneWidget);
      await tester.tap(find.text('ریکارڈ محفوظ کریں (1 طلبہ)'));
      await tester.pumpAndSettle();
      expect(fakeRepo.savedNamaz, hasLength(1));
      expect(fakeRepo.savedNamaz.single.studentId, 's1');
      expect(
          fakeRepo.savedNamaz.single.statusOf(Prayer.fajr), NamazStatus.qada);
    });
  });

  group('tarbiyat entry', () {
    testWidgets('score selectors save', (tester) async {
      await pump(tester, const TarbiyatScreen());
      await tester.tap(find.text('بلال احمد'));
      await tester.pumpAndSettle();

      expect(find.text('اخلاق'), findsOneWidget);
      await tester.ensureVisible(find.text('5 ممتاز').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('5 ممتاز').first); // akhlaq = 5
      await tester.ensureVisible(find.text('4 بہت اچھا').at(1));
      await tester.pumpAndSettle();
      await tester.tap(find.text('4 بہت اچھا').at(1)); // aadab = 4
      await tester.pumpAndSettle();

      await tester.tap(find.text('ریکارڈ محفوظ کریں'));
      await tester.pumpAndSettle();

      expect(fakeRepo.savedTarbiyat, hasLength(1));
      expect(fakeRepo.savedTarbiyat.single.studentId, 's2');
      expect(fakeRepo.savedTarbiyat.single.akhlaq, 5);
      expect(fakeRepo.savedTarbiyat.single.aadab, 4);
    });
  });

  group('dark mode', () {
    testWidgets('hub pumps in dark', (tester) async {
      await pump(tester, const HifzTarbiyatHubScreen(), dark: true);
      expect(find.text('حفظ و تربیت'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('hifz screen pumps in dark', (tester) async {
      await pump(tester, const HifzScreen(), dark: true);
      expect(find.text('احمد علی'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('namaz screen pumps in dark', (tester) async {
      await pump(tester, const NamazScreen(), dark: true);
      expect(find.text('احمد علی'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('tarbiyat screen pumps in dark', (tester) async {
      await pump(tester, const TarbiyatScreen(), dark: true);
      expect(find.text('احمد علی'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
