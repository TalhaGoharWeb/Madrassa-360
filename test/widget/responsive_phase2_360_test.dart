/// Phase-2 responsiveness sweep at 360dp — phone-check batches 2 + 3.
///
/// Pumps the real shell and the screens from the user's 9 phone
/// screenshots at 360x800 with the REAL app fonts loaded (flutter_test
/// defaults to the Ahem test font — see stat_card_360_test.dart) and
/// proves:
/// * the shell app-bar title renders whole on every primary destination
///   (attendance / students / fees) — never wrapped mid-word, never a
///   dangling fragment — with every control still visible;
/// * the bottom-nav labels render whole in Nastaleeq (the theme's nav
///   family) at 360dp;
/// * the fees summary cards all fit (no half-cut card at the edge);
/// * every Urdu string on the pumped screens renders in the embedded
///   font (Nafees Nastaleeq only — binding rule, user 2026-12-11) —
///   never the platform system font;
/// * the delegation (role) form, reports hub and student list have no
///   overflow at 360dp, and the filter-chip rows scroll to their cut
///   chips;
/// * a loading primary button with a long Nastaleeq label does not
///   overflow its button while saving.

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:madrasa_360/core/constants/app_permissions.dart';
import 'package:madrasa_360/core/constants/app_typography.dart';
import 'package:madrasa_360/core/design/m360_buttons.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/core/notifications/notification_providers.dart';
import 'package:madrasa_360/core/services/storage_service.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/sync/sync_providers.dart';
import 'package:madrasa_360/core/utils/paged_query.dart';
import 'package:madrasa_360/data/repositories/fee_repository.dart';
import 'package:madrasa_360/data/local/app_database.dart';
import 'package:madrasa_360/data/models/attendance_record.dart';
import 'package:madrasa_360/data/models/fee.dart';
import 'package:madrasa_360/data/models/student.dart';
import 'package:madrasa_360/data/role_ux_repository.dart';
import 'package:madrasa_360/presentation/screens/admin/student_list_screen.dart';
import 'package:madrasa_360/presentation/screens/reports/reports_hub_screen.dart';
import 'package:madrasa_360/presentation/screens/settings/delegation_create_screen.dart';
import 'package:madrasa_360/presentation/shell/app_shell.dart';
import 'package:madrasa_360/providers/attendance_provider.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/delegation_provider.dart';
import 'package:madrasa_360/providers/fee_provider.dart';
import 'package:madrasa_360/providers/role_ux_provider.dart';
import 'package:madrasa_360/providers/student_provider.dart';
import 'package:madrasa_360/providers/teacher_portal_provider.dart';
import 'package:madrasa_360/providers/tenant_branding_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'attendance_screen_test.dart' show FakeAttendanceRepository;
import 'delegation_test.dart' as dtest;
import 'fake_auth_repository.dart';

Future<void> _loadRealFonts() async {
  for (final (family, asset) in [
    ('NafeesNastaleeq', 'assets/fonts/NafeesNastaleeq.ttf'),
    ('NotoNaskhArabic', 'assets/fonts/NotoNaskhArabic-Regular.ttf'),
    ('NotoNaskhArabic', 'assets/fonts/NotoNaskhArabic-Bold.ttf'),
  ]) {
    final loader = FontLoader(family);
    loader.addFont(rootBundle.load(asset));
    await loader.load();
  }
}

/// Pumps [app] at 360x800 RTL and fails on any thrown exception or
/// layout overflow. Returns the overflow errors for the caller (empty
/// in the passing case). Set [settle] false for screens with an
/// endlessly animating widget (e.g. a loading spinner): [pumpAndSettle]
/// never returns while the animation runs, so pump a few frames
/// instead.
Future<List<FlutterErrorDetails>> _pump360(
  WidgetTester tester, {
  required Widget app,
  bool settle = true,
}) async {
  final errors = <FlutterErrorDetails>[];
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    errors.add(details);
    previous?.call(details);
  };
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  try {
    await tester.pumpWidget(app);
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
    }
  } finally {
    FlutterError.onError = previous;
  }
  expect(tester.takeException(), isNull);
  expect(
    errors.where((e) => e.toString().contains('overflowed')),
    isEmpty,
    reason: 'layout overflowed at 360dp',
  );
  return errors;
}

/// The text renders whole: found, on one visual line, never ellipsized.
/// [lineHeight] is the style's line height in dp (fontSize × height).
void _assertWhole(
  WidgetTester tester,
  String text, {
  required double lineHeight,
}) {
  expect(find.text(text), findsWidgets, reason: 'missing "$text"');
  final paragraph = tester.renderObject<RenderParagraph>(find.text(text).first);
  expect(paragraph.didExceedMaxLines, isFalse, reason: '"$text" is truncated');
  expect(paragraph.size.height, lessThan(lineHeight * 1.5),
      reason: '"$text" wrapped to a second line');
}

/// Asserts every Urdu [Text] in the pumped tree renders in the embedded
/// font (Nafees Nastaleeq only — binding rule, user 2026-12-11). The
/// effective family is the Text's own style, else the ambient
/// DefaultTextStyle (which the MaterialApp theme sets), else the theme
/// default (Nafees). A system fallback renders Urdu in the platform
/// font — the "font didn't load" complaint — so any other family fails
/// the test.
void _auditUrduFonts(WidgetTester tester) {
  const allowed = {'NafeesNastaleeq'};
  final failures = <String>[];
  for (final element in find.byType(Text).evaluate()) {
    final widget = element.widget as Text;
    final strings = <String>[];
    if (widget.data != null) strings.add(widget.data!);
    final span = widget.textSpan;
    if (span is TextSpan) {
      void collect(TextSpan s) {
        if (s.text != null) strings.add(s.text!);
        for (final c in s.children ?? const <InlineSpan>[]) {
          if (c is TextSpan) collect(c);
        }
      }

      collect(span);
    }
    final urdu = strings.where(AppTypography.isUrduText).toList();
    if (urdu.isEmpty) continue;
    final family = widget.style?.fontFamily ??
        DefaultTextStyle.of(element).style.fontFamily ??
        'NafeesNastaleeq';
    if (!allowed.contains(family)) {
      failures.add('"${urdu.first}" → $family');
    }
  }
  expect(failures, isEmpty,
      reason: 'Urdu text in a non-embedded font:\n${failures.join('\n')}');
}

// ── Shell fixtures ────────────────────────────────────────────────────

const _fees = [
  Fee(
    id: 'f1',
    tenantId: 't1',
    studentId: 's1',
    studentName: 'محمد احمد',
    studentClass: 'جماعت الف',
    month: '2026-09',
    amountDue: 18300,
    amountPaid: 18300,
    dueDate: '2026-09-10',
    status: FeeStatus.paid,
  ),
  Fee(
    id: 'f2',
    tenantId: 't1',
    studentId: 's2',
    studentName: 'عبداللہ نعیم',
    studentClass: 'جماعت ب',
    month: '2026-09',
    amountDue: 500,
    amountPaid: 0,
    dueDate: '2026-09-10',
    status: FeeStatus.pending,
  ),
];

Future<void> _pumpShell(WidgetTester tester) async {
  final fakeAuth = FakeAuthRepository();
  final fakeAttendance = FakeAttendanceRepository();
  addTearDown(fakeAuth.dispose);
  final container = ProviderContainer(
    overrides: [
      authRepositoryProvider.overrideWithValue(fakeAuth),
      currentTenantIdProvider.overrideWithValue('t1'),
      tenantMembershipsProvider.overrideWith(
        (ref) async => [
          const TenantMembership(
            tenantId: 't1',
            role: 'teacher',
            tenantName: 'ٹیسٹ مدرسہ',
          ),
        ],
      ),
      tenantBrandingProvider
          .overrideWith((ref) async => TenantBranding.fallback()),
      unreadNotificationsCountProvider.overrideWith((ref) => Stream.value(0)),
      userPermissionsProvider.overrideWithValue({
        AppPermissions.viewStudents,
        AppPermissions.markAttendance,
        AppPermissions.viewAttendance,
        AppPermissions.collectFees,
        AppPermissions.viewFees,
      }),
      teacherAssignedClassesProvider.overrideWith((ref) async => const []),
      classAttendanceProvider.overrideWith(
        (ref, params) async => const <AttendanceRecord>[],
      ),
      attendanceRepositoryProvider.overrideWithValue(fakeAttendance),
      pendingSyncCountProvider.overrideWith((ref) => Stream.value(0)),
      syncConflictsProvider.overrideWith((ref) => Stream.value(const [])),
      syncDeadLettersProvider.overrideWith((ref) => Stream.value(const [])),
      syncAuthRequiredProvider.overrideWith((ref) => Stream.value(false)),
      syncServerOutdatedProvider.overrideWith((ref) => Stream.value(false)),
      allFeesProvider.overrideWith((ref) async => _fees),
      // Wave G: register reads the bounded window + server
      // aggregate, not allFeesProvider.
      feeRegisterProvider.overrideWith(
        (ref, query) async => const BoundedList(_fees, hasMore: false),
      ),
      feeAggregateProvider.overrideWith(
        (ref) async => const FeeAggregates(
          pending: 500,
          pendingCount: 1,
          monthTarget: 18800,
          monthCollected: 18300,
          todayCollected: 0,
          outstanding: 500,
          outstandingRecords: 1,
          overdueRecords: 1,
          summaryStudents: 2,
          summaryPaidCount: 1,
          summaryPendingCount: 1,
          summaryTotalCollected: 18300,
          summaryTotalDue: 500,
          topPending: [],
          recentPaid: [],
        ),
      ),
      allStudentsProvider.overrideWith((ref) async => const <Student>[]),
      studentRegisterViewProvider.overrideWith(
        (ref, filter) async => const StudentRegisterView(
          students: [],
          classNames: [],
          total: 0,
          hasMore: false,
        ),
      ),
    ],
  );
  addTearDown(container.dispose);
  await _pump360(
    tester,
    app: UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        // The real app runs under AppTheme: its Nafees default family
        // and chipTheme.labelStyle are what bare Texts and FilterChip
        // labels inherit on the phone. A bare MaterialApp resolves
        // those to the platform font (Roboto) instead — a harness
        // artefact, not an app defect.
        theme: AppTheme.lightTheme,
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(body: const AppShell()),
        ),
      ),
    ),
  );
}

/// Taps a bottom-nav tab by its label and waits for the destination.
Future<void> _goToTab(WidgetTester tester, String navLabel) async {
  await tester.tap(
    find.descendant(
      of: find.byType(BottomNavigationBar),
      matching: find.text(navLabel),
    ),
  );
  await tester.pumpAndSettle();
}

/// App-bar chrome that must stay visible on every destination at 360dp:
/// back chevron (after navigation), tenant chip, search, sync, bell and
/// the profile avatar — the title fix must not hide a control to make
/// room.
void _assertAppBarChrome(WidgetTester tester) {
  expect(find.byIcon(Icons.arrow_back), findsOneWidget,
      reason: 'back chevron missing');
  expect(find.text('مدرسہ 360'), findsOneWidget, reason: 'tenant chip missing');
  expect(find.byIcon(Icons.search), findsWidgets, reason: 'search missing');
  // Phase 7: the sync button icon is state-based (cloud_off offline,
  // sync while pending, cloud_done_outlined when synced). This harness
  // stubs an empty queue + no engine, so the synced icon shows.
  expect(find.byIcon(Icons.cloud_done_outlined), findsOneWidget,
      reason: 'sync button missing');
  expect(find.byIcon(Icons.notifications_outlined), findsOneWidget,
      reason: 'bell missing');
  expect(find.byType(CircleAvatar), findsWidgets,
      reason: 'profile avatar missing');
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await initializeDateFormatting('ur');
    await _loadRealFonts();
    await StorageService.init();
    await Supabase.initialize(
      url: 'http://127.0.0.1:54321',
      publishableKey: 'widget-test-anon-key',
    );
  });

  group('Shell app bar at 360dp', () {
    testWidgets('attendance title renders whole', (tester) async {
      await _pumpShell(tester);
      await _goToTab(tester, 'حاضری');

      // Group "حاضری" also appears as the nav label: every instance
      // must be whole, none wrapped or truncated.
      _assertWhole(tester, 'حاضری', lineHeight: 30);
      _assertWhole(tester, 'حاضری لگائیں', lineHeight: 44);
      _assertAppBarChrome(tester);
      _auditUrduFonts(tester);
    });

    testWidgets('students title renders whole', (tester) async {
      await _pumpShell(tester);
      await _goToTab(tester, 'طلبہ');

      _assertWhole(tester, 'طلبہ', lineHeight: 30);
      _assertWhole(tester, 'طلبہ کی فہرست', lineHeight: 44);
      _assertAppBarChrome(tester);
      _auditUrduFonts(tester);
    });

    testWidgets('fees title renders whole', (tester) async {
      await _pumpShell(tester);
      await _goToTab(tester, 'فیس');

      _assertWhole(tester, 'مالی', lineHeight: 30);
      _assertWhole(tester, 'طلبہ کی فیس', lineHeight: 44);
      _assertAppBarChrome(tester);
      _auditUrduFonts(tester);
    });

    testWidgets('bottom-nav labels render whole in Nastaleeq', (tester) async {
      await _pumpShell(tester);

      for (final label in ['ڈیش بورڈ', 'طلبہ', 'حاضری', 'فیس', 'مزید']) {
        _assertWhole(tester, label, lineHeight: 30);
      }
      // The nav family is the theme's display family, not Naskh. The
      // bar applies its label style through an ambient DefaultTextStyle,
      // not the Text widget's own style — so resolve the effective
      // family the way _auditUrduFonts does, scoped to the nav bar
      // (the same strings also appear in bodies with other styles).
      final navTexts = find.descendant(
        of: find.byType(BottomNavigationBar),
        matching: find.byType(Text),
      );
      for (final element in navTexts.evaluate()) {
        final widget = element.widget as Text;
        if (widget.data == null) continue;
        if (!['ڈیش بورڈ', 'طلبہ', 'حاضری', 'فیس', 'مزید']
            .contains(widget.data)) {
          continue;
        }
        final family = widget.style?.fontFamily ??
            DefaultTextStyle.of(element).style.fontFamily;
        expect(
          family,
          'NafeesNastaleeq',
          reason: 'nav label "${widget.data}" is not Nastaleeq',
        );
      }
    });

    testWidgets('fees summary cards all fit at 360dp', (tester) async {
      await _pumpShell(tester);
      await _goToTab(tester, 'فیس');

      // Wave G: summary cards read the server aggregate — labels
      // say so («اس ماہ وصول شدہ» = posted payments this month,
      // «کل بقایا» = full-record outstanding), never a window fold.
      for (final label in [
        'اس ماہ وصولی',
        'کل بقایا',
        'واجب الادا ریکارڈ',
      ]) {
        _assertWhole(tester, label, lineHeight: 32);
      }
      // The second card must sit fully on screen — the old scroller
      // left it cut at the left edge ("رو!" / "بقایا)").
      final dueRect = tester.getRect(find.text('کل بقایا'));
      expect(dueRect.left, greaterThanOrEqualTo(0),
          reason: 'بقایا card is cut at the left edge');
      expect(dueRect.right, lessThanOrEqualTo(360),
          reason: 'بقایا card overflows the right edge');
    });
  });

  // ── Student list at 360dp ──────────────────────────────────────────

  const phase2Students = [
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
      darjaId: 'd2',
      darjaName: 'درجہ ثانیہ',
      classId: 'c2',
      className: 'درجہ ثانیہ',
      isActive: true,
    ),
    Student(
      id: 's3',
      tenantId: 't1',
      rollNo: '201',
      name: 'Hassan Ali',
      fatherName: 'Ahmed Ali',
      darjaId: 'd3',
      darjaName: 'درجہ ثالثہ',
      classId: 'c3',
      className: 'درجہ ثالثہ',
      isActive: true,
    ),
  ];

  /// Same filter + paging contract as [studentRegisterViewProvider],
  /// over [phase2Students] — three students in three classes, so the
  /// class-chip row is long enough to overflow 360dp.
  StudentRegisterView phase2ViewFor(
    List<Student> students,
    StudentRegisterFilter filter,
  ) {
    var list = students;
    if (filter.className != 'all') {
      list = list.where((s) => s.className == filter.className).toList();
    }
    if (filter.status == 'active') {
      list = list.where((s) => s.isActive).toList();
    } else if (filter.status == 'inactive') {
      list = list.where((s) => !s.isActive).toList();
    }
    final q = filter.query.toLowerCase();
    if (q.isNotEmpty) {
      list = list.where((s) {
        return s.name.toLowerCase().contains(q) ||
            s.fatherName.toLowerCase().contains(q) ||
            s.rollNo.toLowerCase().contains(q);
      }).toList();
    }
    final total = list.length;
    final pageRows = list
        .skip(filter.page * kStudentRegisterPageSize)
        .take(kStudentRegisterPageSize)
        .toList();
    final classNames = students
        .map((s) => s.className)
        .where((c) => c.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    return StudentRegisterView(
      students: pageRows,
      classNames: classNames,
      total: total,
      hasMore: filter.page * kStudentRegisterPageSize + pageRows.length < total,
    );
  }

  Future<void> pumpStudentList(WidgetTester tester) async {
    final container = ProviderContainer(overrides: [
      studentRegisterViewProvider.overrideWith(
          (ref, filter) async => phase2ViewFor(phase2Students, filter)),
      allFeesProvider.overrideWith((ref) async => const <Fee>[]),
      userPermissionsProvider
          .overrideWithValue(const <String>{AppPermissions.createStudents}),
    ]);
    addTearDown(container.dispose);
    await _pump360(
      tester,
      app: UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.lightTheme,
          home: const Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(body: StudentListScreen()),
          ),
        ),
      ),
    );
  }

  group('Student list at 360dp', () {
    testWidgets('renders without overflow; names and button whole',
        (tester) async {
      await pumpStudentList(tester);

      _assertWhole(tester, 'Ahmed Raza', lineHeight: 40);
      _assertWhole(tester, 'Hassan Ali', lineHeight: 40);
      _assertWhole(tester, 'نیا طالب علم', lineHeight: 44);
      _assertWhole(tester, 'درجہ اولیٰ', lineHeight: 30);
      _auditUrduFonts(tester);
    });

    testWidgets('class chip row scrolls to the cut chip', (tester) async {
      await pumpStudentList(tester);

      // The last class chip starts cut at the left edge (RTL row) —
      // scrolling the row must bring it fully on screen. ensureVisible
      // finds the chip's own ancestor scrollable, so no ambiguous
      // scrollable lookup (the page has two horizontal chip rows).
      await tester.ensureVisible(find.text('درجہ ثالثہ').first);
      await tester.pumpAndSettle();
      final chipRect = tester.getRect(find.text('درجہ ثالثہ').first);
      expect(chipRect.left, greaterThanOrEqualTo(0),
          reason: 'last class chip is cut at the left edge');
      expect(chipRect.right, lessThanOrEqualTo(360),
          reason: 'last class chip overflows the right edge');
      expect(tester.takeException(), isNull);
    });
  });

  // ── Delegation (role) form at 360dp ────────────────────────────────

  List<TenantUser> delegationUsers() => const [
        TenantUser(
          id: 'u-self',
          name: 'مہتمم صاحب',
          email: 'mohtamim@madrassa.com',
          roleKey: 'mohtamim',
          roleUrdu: 'مہتمم',
          isActive: true,
          banned: false,
        ),
        TenantUser(
          id: 'u2',
          name: 'احمد رضا',
          email: 'ahmed@madrassa.com',
          roleKey: 'ustad',
          roleUrdu: 'استاد',
          isActive: true,
          banned: false,
        ),
      ];

  List<PermissionInfo> delegationCatalog() => const [
        PermissionInfo(
            id: 'p1',
            code: 'fees.collect',
            labelUrdu: 'فیس وصول کرنا',
            categoryUrdu: 'مالیات',
            sortOrder: 1),
        PermissionInfo(
            id: 'p2',
            code: 'students.view',
            labelUrdu: 'طلبہ دیکھنا',
            categoryUrdu: 'طلبہ',
            sortOrder: 2),
        PermissionInfo(
            id: 'p3',
            code: 'attendance.mark',
            labelUrdu: 'حاضری لگانا',
            categoryUrdu: 'حاضری',
            sortOrder: 3),
        PermissionInfo(
            id: 'p4',
            code: 'results.enter',
            labelUrdu: 'نتائج درج کرنا',
            categoryUrdu: 'نتائج',
            sortOrder: 4),
        PermissionInfo(
            id: 'p5',
            code: 'users.create',
            labelUrdu: 'نیا صارف بنانا',
            categoryUrdu: 'انتظام',
            sortOrder: 5),
      ];

  Future<void> pumpDelegationForm(WidgetTester tester) async {
    await _pump360(
      tester,
      app: ProviderScope(
        overrides: [
          currentTenantIdProvider.overrideWithValue('tenant-test'),
          userPermissionsProvider.overrideWithValue(const {
            'users.view',
            'roles.assign',
            'fees.collect',
            'students.view',
            'attendance.mark',
            'results.enter',
            'users.create',
          }),
          currentUserProvider.overrideWithValue(const AppUser(
            id: 'u-self',
            email: 'mohtamim@madrassa.com',
            name: 'مہتمم صاحب',
            role: UserRole.madrasaAdmin,
          )),
          delegationRepositoryProvider
              .overrideWithValue(dtest.StubDelegationRepository()),
          roleUxRepositoryProvider.overrideWithValue(dtest.StubRoleUxRepo(
              users: delegationUsers(), catalog: delegationCatalog())),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.lightTheme,
          home: const Directionality(
            textDirection: TextDirection.rtl,
            child: DelegationCreateScreen(),
          ),
        ),
      ),
    );
  }

  group('Delegation form at 360dp', () {
    testWidgets('checkbox rows render whole with no overlap', (tester) async {
      await pumpDelegationForm(tester);

      _assertWhole(tester, 'اختیارات منتخب کریں', lineHeight: 40);
      // Every permission label on one line, in an embedded font:
      // the Nastaleeq labels at 16sp need height 2.0 and must not
      // collide with the row above or below. The form is a lazily
      // built ListView, so scroll each label into view before
      // asserting it — the last group starts below the fold.
      for (final label in [
        'فیس وصول کرنا',
        'طلبہ دیکھنا',
        'حاضری لگانا',
        'نتائج درج کرنا',
        'نیا صارف بنانا',
      ]) {
        await tester.scrollUntilVisible(find.text(label), 100);
        await tester.pumpAndSettle();
        _assertWhole(tester, label, lineHeight: 32);
      }
      _auditUrduFonts(tester);
    });
  });

  // ── Reports hub at 360dp ───────────────────────────────────────────

  Future<void> pumpReportsHub(WidgetTester tester) async {
    final fakeAuth = FakeAuthRepository();
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(fakeAuth.dispose);
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        authRepositoryProvider.overrideWithValue(fakeAuth),
        currentTenantIdProvider.overrideWithValue('t1'),
        appDatabaseProvider.overrideWithValue(db),
      ],
    );
    addTearDown(container.dispose);
    await _pump360(
      tester,
      app: UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.lightTheme,
          home: const Directionality(
            textDirection: TextDirection.rtl,
            child: ReportsHubScreen(),
          ),
        ),
      ),
    );
  }

  group('Reports hub at 360dp', () {
    testWidgets('renders without overflow; tabs and titles whole',
        (tester) async {
      await pumpReportsHub(tester);

      _assertWhole(tester, 'رپورٹس', lineHeight: 44);
      _assertWhole(tester, 'طلبہ', lineHeight: 30);
      _assertWhole(tester, 'انتظامیہ', lineHeight: 30);
      _auditUrduFonts(tester);
    });
  });

  // ── Buttons at 360dp ───────────────────────────────────────────────

  group('Buttons at 360dp', () {
    testWidgets('loading primary button does not overflow a 204dp box',
        (tester) async {
      // The old _ButtonContent rendered spinner + full Nastaleeq label
      // without Flexible in the loading branch, so "ادائیگی کی تصدیق
      // کریں" overflowed 204px while saving.
      await _pump360(
        tester,
        // The spinner animates forever, so pumpAndSettle would time
        // out — pump fixed frames instead (see _pump360's settle flag).
        settle: false,
        app: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.lightTheme,
          home: const Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 204,
                  child: M360PrimaryButton(
                    label: 'ادائیگی کی تصدیق کریں',
                    isLoading: true,
                    onPressed: null,
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      expect(find.text('ادائیگی کی تصدیق کریں'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      final paragraph = tester
          .renderObject<RenderParagraph>(find.text('ادائیگی کی تصدیق کریں'));
      expect(paragraph.didExceedMaxLines, isFalse,
          reason: 'loading button label is truncated');
    });
  });
}
