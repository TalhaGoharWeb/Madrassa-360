/// Submit-guard widget tests (REG-P3-068).
///
/// Guards under test — a second tap / navigation-during-submit must
/// never start a second write:
///   * CollectFeeScreen `_saving`: the confirm button is disabled +
///     loading while the payment is in flight; a double-tap calls
///     applyPayment exactly once. Also pins the REG-P3-066 receipt
///     behaviour: a probe result with unknown totals keeps the
///     previously known balance (never paid 0 / full remaining).
///   * UserWizardScreen `_saving`: the save button is disabled while
///     the create runs; a double-tap creates exactly one auth user.
///   * ExamWizardScreen `_busy`: `_createExam`, `_publishExam` and
///     `_lockExam` each run once under a double-tap.
///
/// Screens are pumped with overridden providers (fake repositories, no
/// network) — harnesses copied from test/widget/phase12_a11y_test.dart
/// (collect fee), test/widget/role_ux_test.dart (user wizard) and
/// test/widget/exam_wizard_marks_test.dart (exam wizard).

import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:madrasa_360/core/constants/app_permissions.dart';
import 'package:madrasa_360/core/design/m360_buttons.dart';
import 'package:madrasa_360/core/notifications/notification_providers.dart';
import 'package:madrasa_360/core/services/role_service.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/utils/paged_query.dart';
import 'package:madrasa_360/data/local/app_database.dart' as adb;
import 'package:madrasa_360/data/local/database_provider.dart';
import 'package:madrasa_360/data/models/fee.dart';
import 'package:madrasa_360/data/models/finance.dart';
import 'package:madrasa_360/data/models/result.dart';
import 'package:madrasa_360/data/models/student.dart';
import 'package:madrasa_360/data/repositories/fee_repository.dart';
import 'package:madrasa_360/data/repositories/result_repository.dart';
import 'package:madrasa_360/data/role_ux_repository.dart';
import 'package:madrasa_360/presentation/screens/dashboards/exam_wizard_screen.dart';
import 'package:madrasa_360/presentation/screens/finance/collect_fee_screen.dart';
import 'package:madrasa_360/presentation/screens/settings/user_wizard_screen.dart';
import 'package:madrasa_360/providers/announcement_provider.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/dashboard_data_provider.dart';
import 'package:madrasa_360/providers/fee_provider.dart';
import 'package:madrasa_360/providers/result_provider.dart';
import 'package:madrasa_360/providers/role_ux_provider.dart';
import 'package:madrasa_360/providers/student_provider.dart';
import 'package:madrasa_360/providers/tenant_branding_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'fake_auth_repository.dart';

// ─────────────────────────────────────────────────────────────
// CollectFeeScreen — fake repository + pump
// ─────────────────────────────────────────────────────────────

class _SlowFeeRepository implements IFeeRepository {
  int applyPaymentCalls = 0;
  Completer<void>? gate;
  FeePaymentResult preset = const FeePaymentResult(
    paymentId: 'pay-1',
    receiptNumber: 'FEE-2026-000001',
    newAmountPaid: 150000,
    newBalance: 0,
  );

  @override
  Future<BoundedList<Fee>> getFeeRegister({
    required String tenantId,
    String query = '',
    int limit = feeRegisterLimit,
  }) async =>
      const BoundedList([], hasMore: false);

  @override
  Future<BoundedList<Fee>> getOutstandingFeesWindow({
    required String tenantId,
    int limit = outstandingFeesLimit,
  }) async =>
      const BoundedList([], hasMore: false);

  @override
  Future<List<Fee>> getAllFees({required String tenantId}) async => [];

  @override
  Future<FeeAggregates> getFeeAggregates({required String tenantId}) =>
      throw UnimplementedError();

  @override
  Future<List<Fee>> getOutstandingFees({required String tenantId}) async => [];

  @override
  Future<List<Fee>> getRecentFees(
          {required String tenantId, int limit = 200}) async =>
      [];

  @override
  Future<Map<String, double>> getPaidTotalsByStudent(List<String> studentIds,
          {required String tenantId}) async =>
      const {};

  @override
  Future<Map<String, FeeStatus>> getFeeStatusByStudent(
          {required String tenantId}) async =>
      const {};

  @override
  Future<List<Fee>> getFeesByStudent(String studentId,
          {required String tenantId}) async =>
      [];

  @override
  Future<List<Fee>> getFeesByMonth(String month,
          {required String tenantId}) async =>
      [];

  @override
  Future<Fee> upsertFee(Fee fee, {required String tenantId}) async => fee;

  @override
  Future<void> deleteFee(String id, {required String tenantId}) async {}

  @override
  Future<FeePaymentResult> applyPayment({
    required String feeId,
    required String studentId,
    required int amountPaisa,
    required String tenantId,
    String? idempotencyKey,
    PaymentMethod paymentMethod = PaymentMethod.cash,
  }) async {
    applyPaymentCalls++;
    if (gate != null) await gate!.future;
    return preset;
  }
}

Fee _collectFee() => Fee(
      id: 'f1',
      tenantId: 't1',
      studentId: 's1',
      studentName: 'احمد',
      studentClass: 'جماعت اول',
      month: '2026-09',
      amountDue: 1500,
      amountPaid: 500,
      dueDate: '2026-09-30',
      status: FeeStatus.partial,
    );

Future<void> _pumpCollectFee(
  WidgetTester tester,
  _SlowFeeRepository repo,
) async {
  // 800 px wide, not 360: the shared _ButtonContent loading row
  // (m360_buttons.dart) renders spinner + the FULL Nastaleeq label
  // with no Flexible, so 'ادائیگی کی تصدیق کریں' overflows 204 px at
  // 360 px while saving — a PRE-EXISTING defect this test surfaced
  // (loading state is never pumped by the Phase 12 overflow tests).
  // The file is outside this worker's scope; the one-line fix
  // (Flexible + ellipsis on the loading label, mirroring the
  // non-loading branch) is recorded as a follow-up. The guard under
  // test here does not depend on the viewport width.
  tester.view.physicalSize = const Size(800, 740);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final fakeAuth = FakeAuthRepository();
  addTearDown(fakeAuth.dispose);
  await tester.pumpWidget(
    ProviderScope(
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
        appDatabaseProvider
            .overrideWith((ref) => adb.AppDatabase(NativeDatabase.memory())),
        feeRepositoryProvider.overrideWithValue(repo),
      ],
      child: MediaQuery(
        data: const MediaQueryData(),
        child: Directionality(
          textDirection: TextDirection.rtl,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            home: Scaffold(body: CollectFeeScreen(fee: _collectFee())),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// Drives step 0 → 1 → 2 (confirm). The amount is pre-filled with the
/// full remaining balance, so no typing is needed.
Future<void> _goToConfirmStep(WidgetTester tester) async {
  // 'فیس وصول کریں' is both the screen title and the step-0 CTA —
  // target the button, not the bare text.
  await tester.tap(find.widgetWithText(M360PrimaryButton, 'فیس وصول کریں'));
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(M360PrimaryButton, 'جاری رکھیں'));
  await tester.pumpAndSettle();
  expect(find.widgetWithText(M360PrimaryButton, 'ادائیگی کی تصدیق کریں'),
      findsOneWidget);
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

  group('CollectFeeScreen _saving guard (REG-P3-068)', () {
    testWidgets('double-tap on confirm calls applyPayment exactly once',
        (tester) async {
      final repo = _SlowFeeRepository()..gate = Completer<void>();
      await _pumpCollectFee(tester, repo);
      await _goToConfirmStep(tester);

      // First tap starts the payment; the gate holds it in flight.
      await tester.tap(find.byType(M360PrimaryButton));
      await tester.pump();

      // While saving the button is disabled + loading.
      final savingBtn = tester.widget<M360PrimaryButton>(
        find.byType(M360PrimaryButton),
      );
      expect(savingBtn.onPressed, isNull);
      expect(savingBtn.isLoading, isTrue);

      // Second tap while saving must not start a second payment.
      await tester.tap(find.byType(M360PrimaryButton));
      await tester.pump();
      expect(repo.applyPaymentCalls, 1);

      // Release the gate: the single payment completes, receipt shows.
      repo.gate!.complete();
      await tester.pumpAndSettle();
      expect(repo.applyPaymentCalls, 1);
      expect(find.text('ادائیگی کامیاب'), findsOneWidget);
    });

    testWidgets(
        'unknown probe totals keep the previous balance on the receipt '
        '(REG-P3-066)', (tester) async {
      final repo = _SlowFeeRepository()
        ..preset = const FeePaymentResult(
          paymentId: 'pay-1',
          receiptNumber: 'FEE-2026-000001',
          newAmountPaid: 0,
          newBalance: 0,
          wasDuplicate: true,
          totalsUnknown: true,
        );
      await _pumpCollectFee(tester, repo);
      await _goToConfirmStep(tester);

      await tester.tap(find.byType(M360PrimaryButton));
      await tester.pumpAndSettle();

      expect(find.text('ادائیگی کامیاب'), findsOneWidget);
      // Previously known: due 1500, paid 500 → remaining 1,000.
      // The receipt must show that — never the 0-paid / 1,500-remaining
      // the old probe returned as fact.
      expect(find.text('1,000 روپے'), findsWidgets);
      expect(find.text('1,500 روپے'), findsNothing);
    });
  });

  group('UserWizardScreen _saving guard (REG-P3-068)', () {
    testWidgets('double-tap on save creates exactly one auth user',
        (tester) async {
      final repo = _SlowRoleUxRepository()..gate = Completer<void>();
      await _pumpUserWizard(tester, repo);

      // Steps 0–3: identity, role, permissions, scope.
      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(0), 'کریم بخش');
      await tester.enterText(fields.at(2), 'karim@madrassa.com');
      await tester.enterText(fields.at(3), 'secret1234'); // 10-char floor
      await _wizardNext(tester); // → role
      await _wizardNext(tester); // → permissions
      await tester.ensureVisible(find.text('مزید اختیارات'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('مزید اختیارات'));
      await tester.pumpAndSettle();
      await _wizardNext(tester); // → scope
      await tester.ensureVisible(find.text('جماعت اول'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('جماعت اول'));
      await tester.pumpAndSettle();
      await _wizardNext(tester); // → summary
      expect(find.text('اس صارف کو یہ اختیارات حاصل ہوں گے:'), findsOneWidget);

      // First tap starts the create; the gate holds it in flight.
      await tester.tap(find.widgetWithText(ElevatedButton, 'محفوظ کریں'));
      await tester.pump();

      // While saving the button is disabled + loading.
      final savingBtn = tester.widget<M360PrimaryButton>(
        find.byType(M360PrimaryButton),
      );
      expect(savingBtn.onPressed, isNull);
      expect(savingBtn.isLoading, isTrue);

      // Second tap while saving must not start a second create.
      await tester.tap(find.byType(M360PrimaryButton));
      await tester.pump();
      expect(repo.createAuthUserCalls, 1);

      // Release the gate: the single create completes, wizard pops.
      repo.gate!.complete();
      await tester.pumpAndSettle();
      expect(repo.createAuthUserCalls, 1);
      expect(repo.calls.where((c) => c.startsWith('createAuthUser:')),
          hasLength(1));
      expect(find.byType(UserWizardScreen), findsNothing);
    });
  });

  group('ExamWizardScreen _busy guard (REG-P3-068)', () {
    testWidgets('double-tap on step-0 next creates exactly one exam',
        (tester) async {
      final db = adb.AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = _SlowResultRepository(db, null)..gate = Completer<void>();
      final container = _examContainer(db, repo);
      await _pumpExamWizard(tester, container);

      await tester.enterText(
          _fieldWithLabel('امتحان کا نام'), 'سہ ماہی امتحان');
      await tester.pump();

      // First tap starts the create; the gate holds it in flight.
      await tester.tap(find.text('آگے'));
      await tester.pump();

      // While busy the next button is disabled (spinner, no label).
      final nextBtn = tester.widget<ElevatedButton>(
        find.byType(ElevatedButton),
      );
      expect(nextBtn.onPressed, isNull);
      expect(repo.createExamCalls, 1);

      // Second tap on the disabled button must not start a second
      // create.
      await tester.tap(find.byType(ElevatedButton));
      await tester.pump();
      expect(repo.createExamCalls, 1);

      repo.gate!.complete();
      await tester.pumpAndSettle();
      expect(repo.createExamCalls, 1);
      expect(find.text('مضامین'), findsOneWidget);
    });

    testWidgets('double-tap on publish / lock runs each transition once',
        (tester) async {
      final db = adb.AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = _SlowResultRepository(db, null);
      final container = _examContainer(db, repo);
      await _pumpExamWizard(tester, container);
      await _goToPublishStep(tester, container);

      // Publish: gate the transition, double-tap, assert one call.
      // (The publish/lock buttons keep their label while busy — only
      // onPressed goes null — so the text finder still resolves.)
      repo.gate = Completer<void>();
      await tester.tap(find.widgetWithText(ElevatedButton, 'نتائج شائع کریں'));
      await tester.pump();
      expect(repo.publishExamCalls, 1);
      await tester.tap(find.widgetWithText(ElevatedButton, 'نتائج شائع کریں'));
      await tester.pump();
      expect(repo.publishExamCalls, 1);
      repo.gate!.complete();
      await tester.pumpAndSettle();
      expect(
          find.text('نتائج شائع ہو گئے ہیں — اب نتائج کی اسکرین پر '
              'دیکھے جا سکتے ہیں'),
          findsOneWidget);

      // Lock: same guard on the now-visible lock button.
      repo.gate = Completer<void>();
      await tester.tap(find.widgetWithText(ElevatedButton, 'نتائج لاک کریں'));
      await tester.pump();
      expect(repo.lockExamCalls, 1);
      await tester.tap(find.widgetWithText(ElevatedButton, 'نتائج لاک کریں'));
      await tester.pump();
      expect(repo.lockExamCalls, 1);
      repo.gate!.complete();
      await tester.pumpAndSettle();
      expect(
          find.text('نتائج شائع اور لاک ہو گئے — نمبر اب تبدیل نہیں '
              'ہو سکتے'),
          findsOneWidget);
    });
  });
}

// ─────────────────────────────────────────────────────────────
// UserWizardScreen — slow stub repository + pump
// ─────────────────────────────────────────────────────────────

List<TenantRoleInfo> _wizardRoles() => [
      const TenantRoleInfo(
        id: 'r-ustad',
        key: 'ustad',
        displayUrdu: 'استاد',
        displayName: 'Ustad',
        description: 'جماعت کا مدرس',
        permissionCodes: {'attendance.mark', 'results.enter'},
      ),
      const TenantRoleInfo(
        id: 'r-daftar',
        key: 'daftar_dar',
        displayUrdu: 'دفتر دار',
        displayName: 'Daftar Dar',
        description: 'دفتری امور',
        permissionCodes: {'students.view'},
      ),
    ];

List<PermissionInfo> _wizardCatalog() => [
      const PermissionInfo(
          id: 'p1',
          code: 'attendance.mark',
          labelUrdu: 'حاضری درج کر سکتا ہے',
          categoryUrdu: 'حاضری',
          sortOrder: 1),
      const PermissionInfo(
          id: 'p2',
          code: 'results.enter',
          labelUrdu: 'نتائج درج کر سکتا ہے',
          categoryUrdu: 'نتائج',
          sortOrder: 2),
      const PermissionInfo(
          id: 'p3',
          code: 'fees.view',
          labelUrdu: 'فیس دیکھ سکتا ہے',
          categoryUrdu: 'مالیات',
          sortOrder: 3),
      const PermissionInfo(
          id: 'p4',
          code: 'fees.collect',
          labelUrdu: 'فیس وصول کر سکتا ہے',
          categoryUrdu: 'مالیات',
          sortOrder: 4),
      const PermissionInfo(
          id: 'p5',
          code: 'users.view',
          labelUrdu: 'صارفین دیکھ سکتا ہے',
          categoryUrdu: 'انتظام',
          sortOrder: 5),
      const PermissionInfo(
          id: 'p6',
          code: 'students.create',
          labelUrdu: 'نیا طالب علم درج کر سکتا ہے',
          categoryUrdu: 'طلبہ',
          sortOrder: 6),
    ];

List<ClassRef> _wizardClasses() => [
      const ClassRef(id: 'c1', name: 'جماعت اول'),
      const ClassRef(id: 'c2', name: 'جماعت دوم'),
    ];

/// Minimal RoleUxRepository stub: only the wizard create path is real
/// (createAuthUser is gated + counted); the rest return empty data.
class _SlowRoleUxRepository implements RoleUxRepository {
  int createAuthUserCalls = 0;
  Completer<void>? gate;
  final List<String> calls = [];

  @override
  String? get currentUserId => 'self-user';

  @override
  Future<List<TenantUser>> listUsers(String tenantId, {String? search}) async =>
      [];

  @override
  Future<List<TenantRoleInfo>> listRoles(String tenantId) async =>
      _wizardRoles();

  @override
  Future<List<PermissionInfo>> permissionCatalog() async => _wizardCatalog();

  @override
  Future<Map<String, int>> roleMemberCounts(String tenantId) async =>
      {'ustad': 1};

  @override
  Future<String> createAuthUser({
    required String name,
    required String phone,
    required String email,
    required String password,
  }) async {
    createAuthUserCalls++;
    calls.add('createAuthUser:$email');
    if (gate != null) await gate!.future;
    return 'new-user-id';
  }

  @override
  Future<void> assignRole({
    required String tenantId,
    required String userId,
    required String roleKey,
  }) async {
    calls.add('assignRole:$userId:$roleKey');
  }

  @override
  Future<void> setUserPermission({
    required String tenantId,
    required String userId,
    required String code,
    required String? effect,
  }) async {}

  @override
  Future<void> syncUserPermissions({
    required String tenantId,
    required String userId,
    required Set<String> templateCodes,
    required Set<String> selectedCodes,
  }) async {
    calls.add('syncUserPermissions:$userId');
  }

  @override
  Future<void> setActive(
      {required String userId, required bool active}) async {}

  @override
  Future<void> deleteAuthUser(String userId) async {}

  @override
  Future<void> writeScopes({
    required String tenantId,
    required String userId,
    required Set<String> codes,
    required ScopeSelection selection,
  }) async {
    calls.add('writeScopes:$userId:${selection.type}');
  }

  @override
  Future<Map<String, String>> userOverrides({
    required String tenantId,
    required String userId,
  }) async =>
      const {};

  @override
  Future<Map<String, ScopeSelection>> userScopes({
    required String tenantId,
    required String userId,
  }) async =>
      const {};

  @override
  Future<List<ClassRef>> listClasses(String tenantId) async => _wizardClasses();

  @override
  Future<List<StudentRef>> searchStudents(
          String tenantId, String query) async =>
      const [];

  @override
  Future<List<AssignedClassInfo>> assignedClasses({
    required String tenantId,
    required String userId,
  }) async =>
      const [];

  @override
  Future<List<AuditRow>> userActivity({
    required String tenantId,
    required String userId,
  }) async =>
      const [];

  @override
  Future<SafetyCheck?> safetyCheck({
    required String tenantId,
    required String userId,
  }) async =>
      null;
}

/// Host page so the wizard can be pushed (and popped) as a real route.
class _WizardHost extends StatelessWidget {
  const _WizardHost({required this.wizard});
  final Widget wizard;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: TextButton(
          onPressed: () => Navigator.push(
              context, MaterialPageRoute(builder: (_) => wizard)),
          child: const Text('open-wizard'),
        ),
      ),
    );
  }
}

Future<void> _pumpUserWizard(
  WidgetTester tester,
  _SlowRoleUxRepository repo,
) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        currentTenantIdProvider.overrideWithValue('tenant-test'),
        userPermissionsProvider
            .overrideWithValue(const {'users.view', 'roles.assign'}),
        roleUxRepositoryProvider.overrideWithValue(repo),
      ],
      child: const MaterialApp(
        home: _WizardHost(wizard: UserWizardScreen()),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('open-wizard'));
  await tester.pumpAndSettle();
}

Future<void> _wizardNext(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(ElevatedButton, 'آگے'));
  await tester.pumpAndSettle();
}

// ─────────────────────────────────────────────────────────────
// ExamWizardScreen — slow repository + pump (REG-P3-068)
// ─────────────────────────────────────────────────────────────

/// LocalResultRepository with a gate + call counters on the three
/// _busy-guarded transitions. Everything else delegates to the real
/// repository against the real in-memory Drift database.
class _SlowResultRepository extends LocalResultRepository {
  _SlowResultRepository(super.db, super.engine);

  int createExamCalls = 0;
  int publishExamCalls = 0;
  int lockExamCalls = 0;
  Completer<void>? gate;

  @override
  Future<Exam> createExam(Exam exam, {required String tenantId}) async {
    createExamCalls++;
    if (gate != null) await gate!.future;
    return super.createExam(exam, tenantId: tenantId);
  }

  @override
  Future<Exam> publishExam(String examId, {required String tenantId}) async {
    publishExamCalls++;
    if (gate != null) await gate!.future;
    return super.publishExam(examId, tenantId: tenantId);
  }

  @override
  Future<Exam> lockExam(String examId, {required String tenantId}) async {
    lockExamCalls++;
    if (gate != null) await gate!.future;
    return super.lockExam(examId, tenantId: tenantId);
  }
}

const _examTestUser = AppUser(
  id: 'u1',
  email: 'test@example.com',
  name: 'ٹیسٹ صارف',
  role: UserRole.teacher,
);

const _examStudent = Student(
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

ProviderContainer _examContainer(
  adb.AppDatabase db,
  _SlowResultRepository repo,
) {
  final container = ProviderContainer(overrides: [
    currentUserProvider.overrideWithValue(_examTestUser),
    userPermissionsProvider.overrideWithValue({
      AppPermissions.viewExams,
      AppPermissions.createExams,
      AppPermissions.enterResults,
      AppPermissions.viewResults,
      AppPermissions.viewStudents,
      AppPermissions.publishResults,
    }),
    activeRoleKeysProvider.overrideWithValue(const ['mumtahin']),
    announcementListProvider.overrideWithValue(const []),
    tenantModulesProvider.overrideWith((ref) async =>
        {'fees', 'academics', 'hostel', 'library', 'exams', 'reports'}),
    currentTenantIdProvider.overrideWithValue('t1'),
    resultRepositoryProvider.overrideWithValue(repo),
    allStudentsProvider.overrideWith((ref) async => [_examStudent]),
    safeDarjaListProvider.overrideWith((ref) async => const []),
  ]);
  addTearDown(container.dispose);
  return container;
}

Future<void> _pumpExamWizard(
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

Finder _fieldWithLabel(String label) => find.ancestor(
      of: find.text(label),
      matching: find.byType(TextField),
    );

/// Drives the wizard 0 → 6 and approves the results, leaving step 7
/// (publish) on screen. Mirrors the _goToMarksStep drive in
/// exam_wizard_marks_test.dart, then continues through review (4),
/// prepare (5) and approval (6).
Future<void> _goToPublishStep(
  WidgetTester tester,
  ProviderContainer container,
) async {
  // Step 0 — exam header (total marks defaults to 100).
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

  // Step 3 — one valid mark, save it.
  await tester.enterText(find.byType(TextFormField), '85');
  await tester.pump();
  await tester.tap(find.textContaining('کے نمبر محفوظ کریں'));
  await tester.pumpAndSettle();
  expect(find.text('1 طلبہ کے نمبر محفوظ ہو گئے'), findsOneWidget);

  // The success snackbar (3 s, floating) covers the bottom bar — let
  // it dismiss before tapping 'آگے', or the taps land on the snackbar
  // and the wizard never advances.
  await tester.pump(const Duration(seconds: 4));
  await tester.pumpAndSettle();
  expect(find.text('1 طلبہ کے نمبر محفوظ ہو گئے'), findsNothing);

  // Steps 4–5 — review + prepare: plain next taps (3 → 4 → 5 → 6).
  await tester.tap(find.text('آگے'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('آگے'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('آگے'));
  await tester.pumpAndSettle();

  // Step 6 — approval: all marks complete + publish permission held.
  expect(find.text('منظور کریں'), findsOneWidget);
  await tester.tap(find.text('منظور کریں'));
  await tester.pumpAndSettle();
  expect(find.text('نتائج منظور ہو گئے'), findsOneWidget);

  // Step 7 — publish screen with the real publish button.
  await tester.tap(find.text('آگے'));
  await tester.pumpAndSettle();
  expect(find.text('نتائج شائع کریں'), findsOneWidget);
}
