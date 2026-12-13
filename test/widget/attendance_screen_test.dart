/// Widget tests for the teacher attendance screen.
///
/// Implementation files under test:
///   lib/presentation/screens/teacher/attendance_screen.dart
///   lib/providers/attendance_provider.dart    (classAttendanceProvider,
///                                             attendanceRecordNotifierProvider)
///   lib/providers/teacher_portal_provider.dart (teacherAssignedClassesProvider)
///   lib/core/services/tenant_context.dart     (currentTenantIdProvider)
///   lib/data/models/attendance_record.dart / attendance_status.dart
///
/// Fakes: [FakeAuthRepository] (auth), [FakeAttendanceRepository] below
/// (records the save call); roster/assignment data come from provider
/// overrides so the real widget tree, merge logic (_effective) and the
/// real [AttendanceRecordNotifier] are exercised.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:madrasa_360/core/constants/app_permissions.dart';
import 'package:madrasa_360/core/constants/app_strings.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/sync/sync_providers.dart';
import 'package:madrasa_360/data/models/academic_calendar.dart';
import 'package:madrasa_360/data/models/attendance_record.dart';
import 'package:madrasa_360/data/models/attendance_status.dart';
import 'package:madrasa_360/data/repositories/attendance_repository.dart';
import 'package:madrasa_360/presentation/screens/teacher/attendance_screen.dart';
import 'package:madrasa_360/providers/academic_calendar_provider.dart';
import 'package:madrasa_360/providers/attendance_provider.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/teacher_portal_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'fake_auth_repository.dart';

/// Records the save call; roster reads come from the
/// [classAttendanceProvider] override, not from here.
class FakeAttendanceRepository implements IAttendanceRepository {
  List<AttendanceRecord>? saved;

  @override
  Future<List<AttendanceRecord>> getClassAttendance({
    required String classId,
    required DateTime date,
    required String tenantId,
    AttendanceTiming? timing,
  }) async =>
      [];

  @override
  Future<void> saveAttendance(List<AttendanceRecord> records) async {
    saved = records;
  }

  @override
  Stream<List<AttendanceRecord>> subscribeToAttendance({
    required String classId,
    required DateTime date,
    required String tenantId,
    AttendanceTiming? timing,
  }) =>
      const Stream.empty();

  @override
  Future<Set<String>> getMarkedClassIds({
    required List<String> classIds,
    required DateTime date,
    required String tenantId,
    AttendanceTiming? timing,
  }) async =>
      {};

  @override
  Future<List<RegisterSummary>> getRegisterSummaries({
    required DateTime date,
    required String tenantId,
  }) async =>
      [];

  @override
  Future<({int present, int absent, int leave})> getDailyStatusCounts({
    required List<String> classIds,
    required DateTime date,
    required String tenantId,
  }) async =>
      (present: 0, absent: 0, leave: 0);

  @override
  Future<Map<String, ({int present, int absent, int leave})>>
      getDailyStatusCountsByClass({
    required List<String> classIds,
    required DateTime date,
    required String tenantId,
  }) async =>
          const {};

  @override
  Future<Map<String, AttendanceStatus>> getStudentDailyStatuses({
    required String studentId,
    required DateTime from,
    required DateTime to,
    required String tenantId,
  }) async =>
      {};
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await initializeDateFormatting('ur');
    // Real app fonts: the Ahem test font's 1em glyphs are far wider
    // than Nafees, so the 360px no-ellipsis assertion below must
    // measure the real font (stat_card_360_test pattern).
    for (final (family, asset) in [
      ('NafeesNastaleeq', 'assets/fonts/NafeesNastaleeq.ttf'),
      ('NotoNaskhArabic', 'assets/fonts/NotoNaskhArabic-Regular.ttf'),
    ]) {
      final loader = FontLoader(family);
      loader.addFont(rootBundle.load(asset));
      await loader.load();
    }
    await Supabase.initialize(
      url: 'http://127.0.0.1:54321',
      publishableKey: 'widget-test-anon-key',
    );
  });

  late FakeAuthRepository fakeAuth;
  late FakeAttendanceRepository fakeAttendance;

  List<AttendanceRecord> roster() => [
        AttendanceRecord(
          id: 'att-1',
          tenantId: 't1',
          studentId: 's1',
          studentName: 'Ali Raza',
          studentRollNo: '101',
          classId: 'c1',
          teacherId: 'user-teacher-1',
          date: '2026-09-25',
          status: AttendanceStatus.present,
        ),
        AttendanceRecord(
          id: 'att-2',
          tenantId: 't1',
          studentId: 's2',
          studentName: 'Bilal Ahmed',
          studentRollNo: '102',
          classId: 'c1',
          teacherId: 'user-teacher-1',
          date: '2026-09-25',
          status: AttendanceStatus.absent,
        ),
      ];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    fakeAuth = FakeAuthRepository();
    fakeAttendance = FakeAttendanceRepository();
  });

  tearDown(() => fakeAuth.dispose());

  Future<ProviderContainer> pumpScreen(
    WidgetTester tester, {
    required List<AssignedClass> classes,
    bool signedIn = false,
  }) async {
    final container = ProviderContainer(
      overrides: [
        authRepositoryProvider.overrideWithValue(fakeAuth),
        currentTenantIdProvider.overrideWithValue('t1'),
        // REG-P2-008: AttendanceScreen now gates on the same permission
        // check as the shell tab (attendance.view OR attendance.mark).
        // Roster tests run as a permitted teacher; the denied case is
        // covered in w4c_navigation_invitations_test.dart.
        userPermissionsProvider.overrideWithValue({
          AppPermissions.viewAttendance,
          AppPermissions.markAttendance,
        }),
        if (signedIn) currentUserProvider.overrideWithValue(fakeTeacherUser()),
        teacherAssignedClassesProvider.overrideWith(
          (ref) async => classes,
        ),
        // Phase 13c: single default timing = legacy register.
        academicCalendarProvider.overrideWith(
          (ref) async => const AcademicCalendar(
            tenantId: 't1',
            timings: [
              AttendanceTiming(
                id: 'timing-default',
                tenantId: 't1',
                nameUrdu: 'روزانہ',
                isDefault: true,
              ),
            ],
            holidays: [],
            settings: TenantCalendarSettings(tenantId: 't1'),
          ),
        ),
        classAttendanceProvider.overrideWith(
          (ref, AttendanceParams params) async => roster(),
        ),
        attendanceRepositoryProvider.overrideWithValue(fakeAttendance),
        pendingSyncCountProvider.overrideWith((ref) => Stream.value(0)),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: AttendanceScreen()),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  const classOne = AssignedClass(id: 'c1', name: 'Class 1');

  group('AttendanceScreen bulk actions', () {
    testWidgets('mark-all-present flips every tile to present', (tester) async {
      await pumpScreen(tester, classes: const [classOne]);

      // Baseline: no pending edits, so the clear-edits button is hidden.
      expect(find.text(AppStrings.clearEdits), findsNothing);

      await tester.tap(find.text(AppStrings.markAllPresent));
      await tester.pumpAndSettle();

      // Bulk action populated _edits → clear button appears.
      // (The save test below verifies the actual status values end-to-end.)
      expect(find.text(AppStrings.clearEdits), findsOneWidget);
    });

    testWidgets('mark-all label renders in full (no ellipsis) at 360px',
        (tester) async {
      // Owner screenshot 13 Dec: «سب کو حا...» — the label shared a
      // half-width row with the date field and truncated.
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await pumpScreen(tester, classes: const [classOne]);

      final label = find.text(AppStrings.markAllPresent);
      expect(label, findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(label);
      expect(
        paragraph.didExceedMaxLines,
        isFalse,
        reason: 'mark-all label must not ellipsise at 360px',
      );

      // Owner screenshot 13 Dec: the sticky-bar WhatsApp button
      // (1 absentee in the roster) truncated to «...WhatsApp».
      final whatsapp = find.text('WhatsApp (1)');
      expect(whatsapp, findsOneWidget);
      expect(
        tester.renderObject<RenderParagraph>(whatsapp).didExceedMaxLines,
        isFalse,
        reason: 'WhatsApp label must not ellipsise at 360px',
      );
    });

    testWidgets('save stores the effective records and shows confirmation',
        (tester) async {
      final container = await pumpScreen(
        tester,
        classes: const [classOne],
        signedIn: true,
      );

      await tester.tap(find.text(AppStrings.markAllPresent));
      await tester.pumpAndSettle();
      await tester.tap(find.text(AppStrings.saveAttendance));
      await tester.pumpAndSettle();

      // The real notifier merged the bulk edit and called the repository.
      expect(fakeAttendance.saved, isNotNull);
      expect(fakeAttendance.saved, hasLength(2));
      expect(
        fakeAttendance.saved!.map((r) => r.status).toSet(),
        {AttendanceStatus.present},
      );
      expect(container.read(attendanceRecordNotifierProvider),
          isA<AsyncData<void>>());
      expect(find.text(AppStrings.attendanceSaved), findsOneWidget);
    });
  });

  group('AttendanceScreen fail-closed', () {
    testWidgets('save button is hidden when no class is assigned',
        (tester) async {
      await pumpScreen(tester, classes: const []);

      // Fail-closed placeholder, no roster, no save possible.
      expect(find.text(AppStrings.noClassAssigned), findsOneWidget);
      // The sticky save bar is not rendered when there's no roster.
      expect(find.text(AppStrings.saveAttendance), findsNothing);
      expect(fakeAttendance.saved, isNull);
    });
  });
}
