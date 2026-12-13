/// تنخواہ — ویجٹ ٹیسٹ (Phase 14e)
/// Salary home at 360px (light + dark): month summary, paid/unpaid
/// rows, pay flow through a fake repository (deduction → net →
/// payslip number), pay-button permission gating, paid row has no
/// pay button (duplicate-month seam).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:madrasa_360/core/constants/app_permissions.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/data/models/finance.dart';
import 'package:madrasa_360/data/models/salary.dart';
import 'package:madrasa_360/data/models/staff.dart';
import 'package:madrasa_360/data/repositories/salary_repository.dart';
import 'package:madrasa_360/presentation/screens/finance/salary_tab.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/salary_provider.dart';
import 'package:madrasa_360/providers/staff_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'fake_auth_repository.dart';

class FakeSalaryRepository implements ISalaryRepository {
  final String month = salaryMonthOf(DateTime.now());

  List<SalaryPayment> get payments => [
        SalaryPayment(
          id: 'sp1',
          tenantId: 't1',
          staffId: 's1',
          salaryMonth: month,
          grossPaisa: 2500000,
          netPaisa: 2500000,
          paidOn: DateTime.now(),
          payslipNumber: 'PAY-00000001',
        ),
      ];

  int payCalls = 0;
  int? lastGrossPaisa;
  int? lastAdvancePaisa;
  String? lastMonth;

  @override
  Future<List<SalaryPayment>> listForMonth({
    required String tenantId,
    required String salaryMonth,
  }) async =>
      salaryMonth == month ? payments : const [];

  @override
  Future<List<SalaryPayment>> listForStaff({
    required String tenantId,
    required String staffId,
  }) async =>
      payments.where((p) => p.staffId == staffId).toList();

  @override
  Future<PaidSalary> paySalary({
    required String tenantId,
    required String staffId,
    required String salaryMonth,
    required int grossPaisa,
    int advancePaisa = 0,
    int absencePaisa = 0,
    int otherPaisa = 0,
    String? deductionNote,
    PaymentMethod method = PaymentMethod.cash,
    DateTime? paidOn,
    String? notes,
    required String idempotencyKey,
  }) async {
    payCalls++;
    lastGrossPaisa = grossPaisa;
    lastAdvancePaisa = advancePaisa;
    lastMonth = salaryMonth;
    return const PaidSalary(id: 'sp-new', payslipNumber: 'PAY-00000002');
  }
}

const _staff = [
  Staff(
    id: 's1',
    tenantId: 't1',
    name: 'مولانا احمد رضا',
    fatherName: 'محمد اسلم',
    designation: 'مدرس',
    phone: '03001112223',
    joiningDate: '2024-01-01',
    salary: 25000,
  ),
  Staff(
    id: 's2',
    tenantId: 't1',
    name: 'حافظ بلال احمد',
    fatherName: 'محمد رمضان',
    designation: 'استاد حفظ',
    phone: '03004445556',
    joiningDate: '2024-06-01',
    salary: 30000,
  ),
];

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
  late FakeSalaryRepository fakeRepo;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    fakeAuth = FakeAuthRepository();
    fakeRepo = FakeSalaryRepository();
  });

  tearDown(() => fakeAuth.dispose());

  Future<void> pump(
    WidgetTester tester, {
    Set<String> permissions = const {
      AppPermissions.viewSalary,
      AppPermissions.paySalary,
    },
    bool dark = false,
  }) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(
      overrides: [
        authRepositoryProvider.overrideWithValue(fakeAuth),
        currentTenantIdProvider.overrideWithValue('t1'),
        userPermissionsProvider.overrideWithValue(permissions),
        salaryRepositoryProvider.overrideWithValue(fakeRepo),
        allStaffProvider.overrideWith((ref) async => _staff),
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
          home: const Scaffold(body: FinanceSalaryTab()),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('home shows summary, paid + unpaid rows at 360px',
      (tester) async {
    await pump(tester);
    expect(find.textContaining('کا خلاصہ'), findsOneWidget);
    expect(find.text('ادا شدہ تنخواہ'), findsOneWidget);
    expect(find.text('باقی تنخواہ'), findsOneWidget);
    expect(find.text('25,000 روپے'), findsWidgets);
    expect(find.text('30,000 روپے'), findsWidgets);
    await tester.scrollUntilVisible(find.text('حافظ بلال احمد'), 300,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    expect(find.text('مولانا احمد رضا'), findsOneWidget);
    expect(find.text('حافظ بلال احمد'), findsOneWidget);
    // Only the unpaid row offers payment (duplicate-month seam).
    expect(find.text('ادا کریں'), findsOneWidget);
  });

  testWidgets('home renders in dark mode at 360px', (tester) async {
    await pump(tester, dark: true);
    expect(find.text('ادا شدہ تنخواہ'), findsOneWidget);
    expect(find.text('ادا کریں'), findsOneWidget);
  });

  testWidgets('pay button hidden without salary.pay', (tester) async {
    await pump(tester, permissions: {AppPermissions.viewSalary});
    expect(find.text('ادا کریں'), findsNothing);
    expect(find.text('ادا شدہ تنخواہ'), findsOneWidget);
  });

  testWidgets('pay flow: deduction → net preview → payslip number',
      (tester) async {
    await pump(tester);
    await tester.scrollUntilVisible(find.text('ادا کریں'), 300,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('ادا کریں'));
    await tester.pumpAndSettle();
    expect(find.textContaining('تنخواہ ادا کریں'), findsWidgets);

    // Gross is prefilled from the staff salary record; enter an
    // advance deduction by field label (index-free).
    expect(find.text('30000'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextField, 'پیشگی کٹوتی (روپے)'),
      '2000',
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('28,000 روپے'), findsOneWidget);

    await tester.ensureVisible(find.text('تنخواہ ادا کریں').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('تنخواہ ادا کریں').last);
    await tester.pumpAndSettle();

    expect(fakeRepo.payCalls, 1);
    expect(fakeRepo.lastGrossPaisa, 3000000);
    expect(fakeRepo.lastAdvancePaisa, 200000);
    expect(fakeRepo.lastMonth, salaryMonthOf(DateTime.now()));
    expect(find.text('تنخواہ ادا ہو گئی'), findsOneWidget);
    expect(find.textContaining('PAY-00000002'), findsOneWidget);
  });
}
