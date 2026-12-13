/// عطیات — ویجٹ ٹیسٹ (Phase 14b)
/// Home fund cards + recent list at 360px (light + dark), record
/// flow through a fake repository (receipt + WhatsApp thanks),
/// record-button permission gating.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_permissions.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/core/utils/whatsapp.dart';
import 'package:madrasa_360/data/models/donations.dart';
import 'package:madrasa_360/data/models/finance.dart';
import 'package:madrasa_360/data/repositories/donations_repository.dart';
import 'package:madrasa_360/presentation/screens/finance/donations_tab.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/donations_provider.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'fake_auth_repository.dart';

class FakeDonationsRepository implements IDonationsRepository {
  final List<Donor> donors = const [
    Donor(
      id: 'd1',
      tenantId: 't1',
      name: 'حاجی محمد رمضان',
      phone: '03001234567',
    ),
  ];

  final List<Donation> donations = [
    Donation(
      id: 'i1',
      tenantId: 't1',
      fund: DonationFund.zakat,
      donorId: 'd1',
      donorName: 'حاجی محمد رمضان',
      amountPaisa: 5000000,
      receivedOn: DateTime.now(),
      receiptNumber: 'RCP-00000007',
    ),
    Donation(
      id: 'i2',
      tenantId: 't1',
      fund: DonationFund.donation,
      amountPaisa: 1000000,
      receivedOn: DateTime.now(),
      receiptNumber: 'RCP-00000008',
    ),
  ];

  int recordCalls = 0;
  String? lastIdempotencyKey;

  @override
  Future<List<Donor>> listDonors({required String tenantId}) async => donors;

  @override
  Future<List<Donation>> listDonations({
    required String tenantId,
    int limit = 500,
  }) async =>
      donations;

  @override
  Future<RecordedDonation> recordDonation({
    required String tenantId,
    required DonationFund fund,
    required int amountPaisa,
    PaymentMethod method = PaymentMethod.cash,
    DateTime? receivedOn,
    String? donorId,
    String? donorName,
    String? donorPhone,
    String? donorAddress,
    bool anonymous = false,
    String? notes,
    required String idempotencyKey,
  }) async {
    recordCalls++;
    lastIdempotencyKey = idempotencyKey;
    return const RecordedDonation(
      id: 'i-new',
      receiptNumber: 'RCP-00000009',
      donorId: 'd-new',
    );
  }

  @override
  Future<void> updateDonor(Donor donor) async {}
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
  late FakeDonationsRepository fakeRepo;
  final launched = <Uri>[];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    fakeAuth = FakeAuthRepository();
    fakeRepo = FakeDonationsRepository();
    launched.clear();
  });

  tearDown(() => fakeAuth.dispose());

  Future<void> pump(
    WidgetTester tester, {
    Set<String> permissions = const {
      AppPermissions.viewDonations,
      AppPermissions.recordDonations,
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
        donationsRepositoryProvider.overrideWithValue(fakeRepo),
        whatsAppLauncherProvider.overrideWithValue((uri) async {
          launched.add(uri);
          return true;
        }),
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
          home: const Scaffold(body: FinanceDonationsTab()),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('home shows fund cards, amanat labels, recent + donors',
      (tester) async {
    await pump(tester);
    expect(find.text('اس ماہ کا خلاصہ'), findsOneWidget);
    expect(find.text('زکوٰۃ (امانت)'), findsWidgets);
    expect(find.text('فطرہ (امانت)'), findsWidgets);
    expect(find.text('50,000 روپے'), findsWidgets);
    await tester.scrollUntilVisible(find.text('حالیہ عطیات'), 300,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.textContaining('گمنام'), 300,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    expect(find.textContaining('گمنام'), findsWidgets);
    await tester.scrollUntilVisible(find.text('عطیہ دہندگان'), 300,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    expect(find.text('عطیہ دہندگان'), findsOneWidget);
    expect(find.text('حاجی محمد رمضان'), findsWidgets);
  });

  testWidgets('home renders in dark mode at 360px', (tester) async {
    await pump(tester, dark: true);
    expect(find.text('اس ماہ کا خلاصہ'), findsOneWidget);
    expect(find.text('نیا عطیہ'), findsOneWidget);
  });

  testWidgets('record button hidden without donations.record', (tester) async {
    await pump(tester, permissions: {AppPermissions.viewDonations});
    expect(find.text('نیا عطیہ'), findsNothing);
    expect(find.text('اس ماہ کا خلاصہ'), findsOneWidget);
  });

  testWidgets('record flow: new donor → receipt → WhatsApp thanks',
      (tester) async {
    await pump(tester);
    await tester.tap(find.text('نیا عطیہ'));
    await tester.pumpAndSettle();
    expect(find.text('نیا عطیہ درج کریں'), findsOneWidget);

    // fields.at(0) is the home search field behind the dialog;
    // then name, phone, address, amount, notes.
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(1), 'حاجی عبد اللہ');
    await tester.enterText(fields.at(2), '03009876543');
    await tester.enterText(fields.at(4), '25000');
    await tester.tap(find.text('زکوٰۃ').last);
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('عطیہ درج کریں'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('عطیہ درج کریں'));
    await tester.pumpAndSettle();

    expect(fakeRepo.recordCalls, 1);
    expect(fakeRepo.lastIdempotencyKey, isNotNull);
    expect(find.text('عطیہ وصول ہو گیا'), findsOneWidget);
    expect(find.textContaining('RCP-00000009'), findsOneWidget);

    await tester.tap(find.text('WhatsApp پر شکریہ بھیجیں'));
    await tester.pumpAndSettle();
    expect(launched, hasLength(1));
    expect(launched.single.host, 'wa.me');
    expect(launched.single.path, '/923009876543');
  });
}
