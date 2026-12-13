/// Wave 4 (W4A) — REG-P1-002 widget test: the profile notification
/// switches are real.
///
/// The old dialog kept each toggle in a local `StatefulBuilder` and never
/// wrote anywhere. This test pumps the real [ProfileScreen], opens the
/// «اطلاعات» dialog, flips the push switch off, and proves:
///   * the local `notification_preferences` row is written (the
///     dispatcher's source of truth — toggling off is honoured);
///   * closing and reopening the dialog shows the switch still off
///     (reload persistence);
///   * the server mirror is attempted and its failure is reported
///     honestly: Supabase is not initialised in tests, so the upsert
///     throws and the screen shows the «اس ڈیوائس پر محفوظ» snackbar
///     instead of pretending the server synced.
///
/// The live-server half of the registry's verify step (server row
/// reflects the toggle) cannot run in the sandbox — it needs a live
/// tenant; the upsert code path + RLS `write_own` policy (017) were
/// verified by reading instead.

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/notifications/notification_models.dart';
import 'package:madrasa_360/core/notifications/notification_preferences.dart';
import 'package:madrasa_360/core/services/role_service.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/data/local/app_database.dart'
    hide NotificationPreferences;
import 'package:madrasa_360/data/local/database_provider.dart';
import 'package:madrasa_360/presentation/screens/common/profile_screen.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/tenant_branding_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _userId = 'user-1';
const _tenantId = 'tenant-1';

AppUser _fakeUser() => const AppUser(
      id: _userId,
      email: 'teacher@test.pk',
      name: 'ٹیسٹ استاد',
      role: UserRole.teacher,
    );

void main() {
  late AppDatabase db;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> pumpProfile(WidgetTester tester) async {
    final container = ProviderContainer(overrides: [
      appDatabaseProvider.overrideWithValue(db),
      currentTenantIdProvider.overrideWithValue(_tenantId),
      currentUserProvider.overrideWithValue(_fakeUser()),
      tenantBrandingProvider
          .overrideWith((ref) async => TenantBranding.fallback()),
      userPermissionsProvider.overrideWithValue(<String>{}),
      activeRoleKeysProvider.overrideWithValue(<String>[]),
      displayNameProvider('اپنا نام شامل کریں').overrideWithValue('ٹیسٹ استاد'),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: ProfileScreen())),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openNotificationDialog(WidgetTester tester) async {
    await tester.tap(find.text('اطلاعات'));
    await tester.pumpAndSettle();
    expect(find.text('اطلاعات کی ترتیبات'), findsOneWidget);
  }

  testWidgets('notification dialog shows the three real channels, all on',
      (tester) async {
    await pumpProfile(tester);
    await openNotificationDialog(tester);

    expect(find.text('درونِ ایپ اطلاعات'), findsOneWidget);
    expect(find.text('پش اطلاعات'), findsOneWidget);
    expect(find.text('ای میل اطلاعات'), findsOneWidget);
    // The four fake category rows are gone.
    expect(find.text('کلاس کی اطلاعات'), findsNothing);
    expect(find.text('امتحانات کی اطلاعات'), findsNothing);
    expect(find.text('فیس کی اطلاعات'), findsNothing);
    expect(find.text('تقسیمات کی اطلاعات'), findsNothing);
    // All three switches start on (default-on contract).
    final switches = tester.widgetList<Switch>(find.byType(Switch));
    expect(switches, hasLength(3));
    expect(switches.every((s) => s.value), isTrue);
  });

  testWidgets('toggling push off persists locally and survives dialog reopen',
      (tester) async {
    await pumpProfile(tester);
    await openNotificationDialog(tester);

    // Push is the second channel (in_app, push, email).
    await tester.tap(find.byType(Switch).at(1));
    await tester.pumpAndSettle();

    // Local row written — the dispatcher honours this at drain time.
    expect(
      await NotificationPreferences(db).isEnabled(
        userId: _userId,
        tenantId: _tenantId,
        channel: NotificationChannelId.push,
      ),
      isFalse,
    );
    // Switch re-renders from the stored row.
    expect(tester.widget<Switch>(find.byType(Switch).at(1)).value, isFalse);
    // Server mirror failed (no Supabase in tests) — reported honestly,
    // not pretended.
    expect(
      find.text('ترجیح اس ڈیوائس پر محفوظ ہو گئی؛ سرور سے رابطہ نہیں ہو سکا'),
      findsOneWidget,
    );

    // Close and reopen: the toggle stays off (reload persistence).
    await tester.tap(find.text('بند کریں'));
    await tester.pumpAndSettle();
    expect(find.text('اطلاعات کی ترتیبات'), findsNothing);
    // The honest-failure snackbar floats over the bottom of the 600px
    // test viewport — exactly where the «اطلاعات» tile sits — and would
    // swallow the reopen tap. Let it expire first (Wave D: snackbar
    // duration scales with Urdu length, up to 10s).
    await tester.pump(const Duration(seconds: 11));
    await tester.pumpAndSettle();
    await openNotificationDialog(tester);
    expect(tester.widget<Switch>(find.byType(Switch).at(1)).value, isFalse);
    // Other channels untouched.
    expect(tester.widget<Switch>(find.byType(Switch).at(0)).value, isTrue);
    expect(tester.widget<Switch>(find.byType(Switch).at(2)).value, isTrue);
  });
}
