/// قسطیں + استاد PIN — ویجٹ ٹیسٹ (Phase 15c)
/// Installments section (schedule states, create flow, read-only
/// parent view) and teacher PIN sheet + settings at 360px, dark.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/security/secure_auth_storage.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/teacher_pin/teacher_pin.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/data/models/installments.dart';
import 'package:madrasa_360/data/models/staff.dart';
import 'package:madrasa_360/data/repositories/installments_repository.dart';
import 'package:madrasa_360/presentation/screens/finance/installments_section.dart';
import 'package:madrasa_360/presentation/screens/settings/teacher_pin_screen.dart';
import 'package:madrasa_360/presentation/widgets/teacher_pin_gate.dart';
import 'package:madrasa_360/providers/installments_provider.dart';
import 'package:madrasa_360/providers/staff_provider.dart';
import 'package:madrasa_360/providers/teacher_pin_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeInstallmentsRepository implements IInstallmentsRepository {
  FeeInstallmentPlan? plan;
  Map<String, dynamic>? createdWith;

  @override
  Future<List<FeeInstallmentPlan>> activePlans(
          {required String tenantId}) async =>
      plan == null ? const [] : [plan!];

  @override
  Future<FeeInstallmentPlan?> activePlanForStudent({
    required String tenantId,
    required String studentId,
  }) async =>
      plan;

  @override
  Future<FeeInstallmentPlan> createPlan({
    required String tenantId,
    required String studentId,
    required int totalPaisa,
    required int baselinePaidPaisa,
    required List<FeeInstallment> schedule,
    String? note,
    String? idempotencyKey,
  }) async {
    createdWith = {
      'totalPaisa': totalPaisa,
      'baselinePaidPaisa': baselinePaidPaisa,
      'count': schedule.length,
    };
    plan = FeeInstallmentPlan(
      id: 'p-new',
      tenantId: tenantId,
      studentId: studentId,
      totalPaisa: totalPaisa,
      baselinePaidPaisa: baselinePaidPaisa,
      installmentCount: schedule.length,
      status: 'active',
      installments: schedule,
    );
    return plan!;
  }

  @override
  Future<void> cancelPlan({required String planId}) async {
    plan = null;
  }
}

FeeInstallmentPlan _seedPlan() {
  final now = DateTime.now();
  return FeeInstallmentPlan(
    id: 'p1',
    tenantId: 't1',
    studentId: 's1',
    totalPaisa: 300000,
    baselinePaidPaisa: 0,
    installmentCount: 3,
    status: 'active',
    installments: [
      FeeInstallment(
          seq: 1,
          amountPaisa: 100000,
          dueOn: now.subtract(const Duration(days: 40))),
      FeeInstallment(
          seq: 2,
          amountPaisa: 100000,
          dueOn: now.subtract(const Duration(days: 5))),
      FeeInstallment(
          seq: 3,
          amountPaisa: 100000,
          dueOn: now.add(const Duration(days: 25))),
    ],
  );
}

const _staff = [
  Staff(
    id: 'staff1',
    tenantId: 't1',
    name: 'مولانا احمد',
    fatherName: 'محمد اسلم',
    designation: 'استاد',
    phone: '03001234567',
    joiningDate: '2024-01-01',
    userId: 'user-ustaz',
  ),
];

void main() {
  late FakeInstallmentsRepository fakeRepo;
  late TeacherPinStore pinStore;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    pinStore = TeacherPinStore(prefs: prefs, secure: MemorySecureValueStore());
    fakeRepo = FakeInstallmentsRepository();
  });

  Future<ProviderContainer> pump(
    WidgetTester tester,
    Widget screen, {
    bool dark = false,
    bool scrollable = true,
  }) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(
      overrides: [
        currentTenantIdProvider.overrideWithValue('t1'),
        installmentsRepositoryProvider.overrideWithValue(fakeRepo),
        teacherPinStoreProvider.overrideWithValue(pinStore),
        teacherPinEnabledProvider.overrideWith((ref) async => true),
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
          home: Scaffold(
              body: scrollable ? SingleChildScrollView(child: screen) : screen),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  group('installments section', () {
    testWidgets('schedule shows paid/overdue/upcoming at 360px',
        (tester) async {
      fakeRepo.plan = _seedPlan();
      await pump(
        tester,
        const InstallmentsSection(
          studentId: 's1',
          studentName: 'احمد علی',
          outstandingRupees: 2000,
          totalPaidRupees: 1000, // first installment covered
          canCollect: true,
        ),
      );
      expect(find.textContaining('قسط 1'), findsOneWidget);
      expect(find.text('ادا شدہ'), findsOneWidget);
      expect(find.text('واجب الادا'), findsOneWidget);
      expect(find.text('آنے والی'), findsOneWidget);
      expect(find.text('منصوبہ ختم کریں'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('read-only (parent): no create/cancel buttons', (tester) async {
      fakeRepo.plan = _seedPlan();
      await pump(
        tester,
        const InstallmentsSection(
          studentId: 's1',
          studentName: '',
          outstandingRupees: 2000,
          totalPaidRupees: 1000,
          canCollect: false,
        ),
      );
      expect(find.text('منصوبہ ختم کریں'), findsNothing);
      expect(find.text('قسط منصوبہ بنائیں'), findsNothing);
      expect(find.text('واجب الادا'), findsOneWidget);
    });

    testWidgets('create plan flow sends total/baseline/count', (tester) async {
      await pump(
        tester,
        const InstallmentsSection(
          studentId: 's1',
          studentName: 'احمد علی',
          outstandingRupees: 4050,
          totalPaidRupees: 2000,
          canCollect: true,
        ),
      );
      expect(find.text('کوئی قسط منصوبہ نہیں ہے۔'), findsOneWidget);
      await tester.tap(find.text('قسط منصوبہ بنائیں'));
      await tester.pumpAndSettle();
      // Total prefilled from outstanding; count default 3.
      expect(find.text('4050'), findsOneWidget);
      await tester.tap(find.text('منصوبہ بنائیں'));
      await tester.pumpAndSettle();
      expect(fakeRepo.createdWith?['totalPaisa'], 405000);
      expect(fakeRepo.createdWith?['baselinePaidPaisa'], 200000);
      expect(fakeRepo.createdWith?['count'], 3);
      expect(find.textContaining('قسط 1'), findsOneWidget);
    });

    testWidgets('dark pump', (tester) async {
      fakeRepo.plan = _seedPlan();
      await pump(
        tester,
        const InstallmentsSection(
          studentId: 's1',
          studentName: 'احمد علی',
          outstandingRupees: 2000,
          totalPaidRupees: 1000,
          canCollect: true,
        ),
        dark: true,
      );
      expect(find.text('واجب الادا'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('teacher PIN gate', () {
    testWidgets('wrong PIN rejected, right PIN returns attribution',
        (tester) async {
      await pinStore.setPin('t1', 'staff1', '1234');
      TeacherAttribution? result;
      await pump(
        tester,
        Consumer(
          builder: (context, ref, _) => ElevatedButton(
            onPressed: () async {
              final gate = await ensureTeacherPin(context, ref);
              result = gate.attribution;
            },
            child: const Text('حاضری محفوظ کریں'),
          ),
        ),
      );
      await tester.tap(find.text('حاضری محفوظ کریں'));
      await tester.pumpAndSettle();
      expect(find.text('استاد کی شناخت'), findsOneWidget);

      // Pick the ustaz.
      await tester.tap(find.text('استاد منتخب کریں'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('مولانا احمد').last);
      await tester.pumpAndSettle();

      // Wrong PIN 9999.
      for (final d in ['9', '9', '9', '9']) {
        await tester.tap(find.text(d).last);
        await tester.pumpAndSettle();
      }
      expect(find.textContaining('PIN غلط ہے'), findsOneWidget);
      expect(result, isNull);

      // Right PIN 1234.
      for (final d in ['1', '2', '3', '4']) {
        await tester.tap(find.text(d).last);
        await tester.pumpAndSettle();
      }
      expect(result?.staffName, 'مولانا احمد');
      expect(result?.userId, 'user-ustaz');
    });

    testWidgets('settings screen lists staff and switch', (tester) async {
      await pinStore.setPin('t1', 'staff1', '1234');
      await pump(tester, const TeacherPinScreen(), scrollable: false);
      expect(find.text('استاد PIN فعال کریں'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('مولانا احمد'), 200);
      await tester.pumpAndSettle();
      expect(find.text('مولانا احمد'), findsOneWidget);
      expect(find.text('PIN مقرر ہے'), findsOneWidget);
      expect(find.text('PIN مقرر کریں'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
