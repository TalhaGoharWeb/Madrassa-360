/// نقل، مسجد، کینٹین، اجلاس، فارغ التحصیل — ویجٹ ٹیسٹ (Phase 15d)
/// Each module home at 360px + dark, permission gating, quick-sale
/// and charge flows through fake repositories.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:madrasa_360/core/constants/app_permissions.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/data/models/canteen.dart';
import 'package:madrasa_360/data/models/masjid.dart';
import 'package:madrasa_360/data/models/meetings.dart';
import 'package:madrasa_360/data/models/student.dart';
import 'package:madrasa_360/data/models/transport.dart';
import 'package:madrasa_360/data/repositories/canteen_repository.dart';
import 'package:madrasa_360/data/repositories/masjid_repository.dart';
import 'package:madrasa_360/data/repositories/meetings_repository.dart';
import 'package:madrasa_360/data/repositories/transport_repository.dart';
import 'package:madrasa_360/presentation/screens/canteen/canteen_screen.dart';
import 'package:madrasa_360/presentation/screens/masjid/masjid_screen.dart';
import 'package:madrasa_360/presentation/screens/meetings/meetings_screen.dart';
import 'package:madrasa_360/presentation/screens/students/alumni_screen.dart';
import 'package:madrasa_360/presentation/screens/transport/transport_screen.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/canteen_provider.dart';
import 'package:madrasa_360/providers/masjid_provider.dart';
import 'package:madrasa_360/providers/meetings_provider.dart';
import 'package:madrasa_360/providers/student_provider.dart';
import 'package:madrasa_360/providers/transport_provider.dart';

class FakeTransportRepo implements ITransportRepository {
  int chargeCalls = 0;

  @override
  Future<List<TransportRoute>> listRoutes({required String tenantId}) async =>
      const [
        TransportRoute(
          id: 'r1',
          tenantId: 't1',
          name: 'روٹ الف — بازار',
          vehicleNo: 'LES-123',
          driverName: 'محمد رمضان',
          driverPhone: '03001234567',
          capacity: 20,
          monthlyFee: 1500,
        ),
      ];

  @override
  Future<List<TransportStudent>> activeRiders(
          {required String tenantId}) async =>
      const [
        TransportStudent(
          id: 'a1',
          tenantId: 't1',
          routeId: 'r1',
          studentId: 's1',
          studentName: 'احمد علی',
          stopName: 'چوک',
        ),
      ];

  @override
  Future<TransportChargeResult> chargeMonthlyFee({
    required String tenantId,
    required String month,
  }) async {
    chargeCalls++;
    return const TransportChargeResult(charged: 1, skipped: 0, total: 1500);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

class FakeMasjidRepo implements IMasjidRepository {
  @override
  Future<List<PrayerTime>> prayerTimes({required String tenantId}) async =>
      const [
        PrayerTime(
            tenantId: 't1',
            prayer: Prayer.fajr,
            adhanTime: '05:15',
            jamaatTime: '05:30'),
        PrayerTime(
            tenantId: 't1',
            prayer: Prayer.maghrib,
            adhanTime: '17:45',
            jamaatTime: '17:55'),
      ];

  @override
  Future<List<MasjidDuty>> duties({
    required String tenantId,
    required DateTime from,
    required DateTime to,
  }) async =>
      [
        MasjidDuty(
          id: 'd1',
          tenantId: 't1',
          dutyDate: from,
          role: DutyRole.imam,
          personName: 'مولانا عبداللہ',
        ),
      ];

  @override
  Future<List<KhutbahEntry>> khutbah({required String tenantId}) async => [
        KhutbahEntry(
          id: 'k1',
          tenantId: 't1',
          date: DateTime(2026, 12, 18),
          khateeb: 'مولانا عبداللہ',
          topic: 'نماز کی اہمیت',
        ),
      ];

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

class FakeCanteenRepo implements ICanteenRepository {
  final List<({String itemId, int qty})> sales = [];

  @override
  Future<List<CanteenItem>> listItems({required String tenantId}) async =>
      const [
        CanteenItem(
            id: 'i1',
            tenantId: 't1',
            name: 'چائے',
            pricePaisa: 5000,
            stock: 10),
        CanteenItem(
            id: 'i2', tenantId: 't1', name: 'بسکٹ', pricePaisa: 3000, stock: 2),
      ];

  @override
  Future<int> recordSale({
    required String tenantId,
    required String itemId,
    required int qty,
    String? studentId,
    String? idempotencyKey,
  }) async {
    sales.add((itemId: itemId, qty: qty));
    return 5000 * qty;
  }

  @override
  Future<List<CanteenSale>> salesForDate({
    required String tenantId,
    required DateTime date,
  }) async =>
      [
        CanteenSale(
          id: 's1',
          tenantId: 't1',
          itemId: 'i1',
          itemName: 'چائے',
          qty: 2,
          unitPricePaisa: 5000,
          amountPaisa: 10000,
          soldOn: date,
        ),
      ];

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

class FakeMeetingsRepo implements IMeetingsRepository {
  @override
  Future<List<Meeting>> listMeetings({required String tenantId}) async => [
        Meeting(
          id: 'm1',
          tenantId: 't1',
          title: 'اساتذہ اجلاس',
          meetingAt: DateTime(2026, 12, 12, 10, 0),
          attendees: 'تمام اساتذہ',
          decisions: 'حاضری سخت ہوگی',
        ),
      ];

  @override
  Future<Map<String, AlumniProfile>> alumniProfiles(
          {required String tenantId}) async =>
      const {
        's9': AlumniProfile(
          tenantId: 't1',
          studentId: 's9',
          graduationYear: 2024,
          darjaCompleted: 'دورہ حدیث',
          occupation: 'امام مسجد',
        ),
      };

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

Student _alumni() => const Student(
      id: 's9',
      tenantId: 't1',
      rollNo: 'D-001',
      name: 'احمد علی',
      fatherName: 'محمد اسلم',
      darjaId: '',
      darjaName: 'دورہ حدیث',
      classId: '',
      className: '',
      status: Student.statusGraduated,
      isActive: false,
    );

Future<void> _pump(
  WidgetTester tester, {
  required Widget child,
  required Set<String> permissions,
  bool dark = false,
}) async {
  tester.view.physicalSize = const Size(360, 740);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        currentTenantIdProvider.overrideWithValue('t1'),
        userPermissionsProvider.overrideWithValue(permissions),
        transportRepositoryProvider.overrideWithValue(FakeTransportRepo()),
        masjidRepositoryProvider.overrideWithValue(FakeMasjidRepo()),
        canteenRepositoryProvider.overrideWithValue(FakeCanteenRepo()),
        meetingsRepositoryProvider.overrideWithValue(FakeMeetingsRepo()),
        allStudentsProvider.overrideWith((ref) async => [_alumni()]),
      ],
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        home: Scaffold(body: child),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    await initializeDateFormatting('ur');
    await initializeDateFormatting('en');
  });

  testWidgets('transport routes + occupancy at 360px', (tester) async {
    await _pump(
      tester,
      child: const TransportScreen(),
      permissions: {
        AppPermissions.viewTransport,
        AppPermissions.manageTransport,
      },
    );
    expect(find.text('روٹ الف — بازار'), findsOneWidget);
    expect(find.textContaining('سوار 1 از 20'), findsWidgets);
    expect(find.text('نیا راستہ'), findsOneWidget);
    expect(find.text('نقل فیس شامل کریں'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('transport view-only dark: no manage buttons', (tester) async {
    await _pump(
      tester,
      child: const TransportScreen(),
      permissions: {AppPermissions.viewTransport},
      dark: true,
    );
    expect(find.text('روٹ الف — بازار'), findsOneWidget);
    expect(find.text('نیا راستہ'), findsNothing);
    expect(find.text('نقل فیس شامل کریں'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('transport no permission: honest denial', (tester) async {
    await _pump(
      tester,
      child: const TransportScreen(),
      permissions: const {},
    );
    expect(find.textContaining('اجازت نہیں'), findsOneWidget);
  });

  testWidgets('masjid times display + duty + khutbah at 360px', (tester) async {
    await _pump(
      tester,
      child: const MasjidScreen(),
      permissions: {AppPermissions.viewMasjid, AppPermissions.manageMasjid},
    );
    expect(find.text('فجر'), findsOneWidget);
    expect(find.textContaining('جماعت 5:30 صبح'), findsOneWidget);
    expect(find.textContaining('جماعت 5:55 شام'), findsOneWidget);
    // Unset prayer renders honestly, not invented.
    expect(find.text('عشاء'), findsOneWidget);
    await tester.scrollUntilVisible(find.textContaining('مولانا عبداللہ'), 200);
    expect(find.textContaining('امام: مولانا عبداللہ'), findsOneWidget);
    await tester.scrollUntilVisible(find.textContaining('نماز کی اہمیت'), 200);
    expect(find.textContaining('موضوع: نماز کی اہمیت'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('masjid view-only dark: no add buttons', (tester) async {
    await _pump(
      tester,
      child: const MasjidScreen(),
      permissions: {AppPermissions.viewMasjid},
      dark: true,
    );
    expect(find.text('فجر'), findsOneWidget);
    expect(find.text('ڈیوٹی شامل کریں'), findsNothing);
    expect(find.text('خطبہ شامل کریں'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('canteen items, low stock, today total at 360px', (tester) async {
    await _pump(
      tester,
      child: const CanteenScreen(),
      permissions: {AppPermissions.viewCanteen, AppPermissions.manageCanteen},
    );
    expect(find.text('چائے'), findsWidgets);
    expect(find.textContaining('اسٹاک کم ہے'), findsOneWidget);
    expect(find.textContaining('آج کی فروخت:'), findsOneWidget);
    expect(find.text('بیچیں'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('canteen quick sale through fake repo', (tester) async {
    final repo = FakeCanteenRepo();
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentTenantIdProvider.overrideWithValue('t1'),
          userPermissionsProvider.overrideWithValue({
            AppPermissions.viewCanteen,
            AppPermissions.manageCanteen,
          }),
          canteenRepositoryProvider.overrideWithValue(repo),
          allStudentsProvider.overrideWith((ref) async => const []),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const Scaffold(body: CanteenScreen()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('بیچیں').first);
    await tester.pumpAndSettle();
    expect(find.text('چائے بیچیں'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.add_circle_outline));
    await tester.pumpAndSettle();
    await tester.tap(find.text('فروخت درج کریں'));
    await tester.pumpAndSettle();
    expect(repo.sales, hasLength(1));
    expect(repo.sales.single.qty, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('canteen view-only dark: no sell buttons', (tester) async {
    await _pump(
      tester,
      child: const CanteenScreen(),
      permissions: {AppPermissions.viewCanteen},
      dark: true,
    );
    expect(find.text('چائے'), findsWidgets);
    expect(find.text('بیچیں'), findsNothing);
    expect(find.text('نئی چیز'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('meetings list + decisions expand at 360px', (tester) async {
    await _pump(
      tester,
      child: const MeetingsScreen(),
      permissions: {
        AppPermissions.viewMeetings,
        AppPermissions.manageMeetings,
      },
    );
    expect(find.text('اساتذہ اجلاس'), findsOneWidget);
    await tester.tap(find.text('اساتذہ اجلاس'));
    await tester.pumpAndSettle();
    expect(find.textContaining('حاضری سخت ہوگی'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('meetings no permission: honest denial', (tester) async {
    await _pump(
      tester,
      child: const MeetingsScreen(),
      permissions: const {},
      dark: true,
    );
    expect(find.textContaining('اجازت نہیں'), findsOneWidget);
  });

  testWidgets('alumni list with profile extras at 360px', (tester) async {
    await _pump(
      tester,
      child: const AlumniScreen(),
      permissions: {
        AppPermissions.viewStudents,
        AppPermissions.editStudents,
      },
    );
    expect(find.text('احمد علی'), findsOneWidget);
    expect(find.textContaining('فراغت 2024'), findsOneWidget);
    expect(find.textContaining('امام مسجد'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('alumni search filters', (tester) async {
    await _pump(
      tester,
      child: const AlumniScreen(),
      permissions: {AppPermissions.viewStudents},
      dark: true,
    );
    await tester.enterText(find.byType(TextField).first, 'خالد');
    await tester.pumpAndSettle();
    expect(find.text('احمد علی'), findsNothing);
    expect(find.textContaining('کوئی نہیں ملا'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
