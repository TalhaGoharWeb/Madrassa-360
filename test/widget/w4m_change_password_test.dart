// Wave 4 mop-up (W4M) — REG-P3-056 forced password change.
//
// Implementation files under test:
//   lib/presentation/screens/auth/change_password_screen.dart
//   lib/presentation/screens/auth/auth_routing.dart (mustChangePassword)
//
// Forced mode blocks exit until the password is changed, calls the
// migration-059 `clear_must_change_password()` RPC after a successful
// change, and reports an RPC failure honestly with a retry instead of
// pretending the flag cleared.
//
// Fakes: [FakeAuthRepository] overrides [authRepositoryProvider] with an
// updatePassword handler that succeeds; [currentTenantIdProvider] is
// overridden to a dummy tenant so the RPC is attempted. Supabase is
// initialized to a dummy URL, so the RPC attempt fails (connection
// refused) — which is exactly the failure path this test pins. No
// network beyond localhost is touched.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/presentation/screens/auth/auth_routing.dart';
import 'package:madrasa_360/presentation/screens/auth/change_password_screen.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'fake_auth_repository.dart';

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'http://127.0.0.1:54321',
      publishableKey: 'widget-test-anon-key',
    );
  });

  late FakeAuthRepository fakeAuth;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    fakeAuth = FakeAuthRepository();
    fakeAuth.updatePasswordHandler = (_) async {};
  });

  tearDown(() => fakeAuth.dispose());

  group('mustChangePassword flag read', () {
    test('returns false when the read fails (offline / pre-059 server)',
        () async {
      // Dummy Supabase URL: the select is refused, so the helper must
      // fail closed to false — the gate never strands an offline user.
      expect(
        await mustChangePassword(tenantId: 't1', userId: 'u1'),
        isFalse,
      );
    });
  });

  group('ChangePasswordScreen forced mode', () {
    Future<void> pumpForced(WidgetTester tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authRepositoryProvider.overrideWithValue(fakeAuth),
            currentTenantIdProvider.overrideWithValue('tenant-1'),
          ],
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) =>
                            const ChangePasswordScreen(forced: true),
                      ),
                    ),
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    Finder newPasswordField() =>
        find.widgetWithText(TextFormField, 'نیا پاس ورڈ');
    Finder confirmField() =>
        find.widgetWithText(TextFormField, 'پاس ورڈ کی تصدیق');
    Finder submitButton() =>
        find.widgetWithText(ElevatedButton, 'پاس ورڈ تبدیل کریں');

    testWidgets('blocks exit until changed; RPC failure is honest + retryable',
        (tester) async {
      await pumpForced(tester);

      // Forced-mode explanation, and NO back affordance while the
      // form shows (exit is blocked until the password changes).
      expect(
        find.text(
          'پہلی بار لاگ ان پر پاس ورڈ تبدیل کرنا ضروری ہے۔ اپنا نیا پاس ورڈ درج کریں۔ کم از کم 10 حروف ہونا ضروری ہے۔',
        ),
        findsOneWidget,
      );
      expect(find.byTooltip('واپس'), findsNothing);

      await tester.enterText(newPasswordField(), 'newpassword123');
      await tester.enterText(confirmField(), 'newpassword123');
      await tester.ensureVisible(submitButton());
      await tester.pumpAndSettle();
      await tester.tap(submitButton());
      await tester.pumpAndSettle();

      // The password change itself succeeded…
      expect(find.text('پاس ورڈ تبدیل ہو گیا'), findsOneWidget);
      // …but the flag-clear RPC failed against the dummy server, and
      // the screen says so plainly with a retry — never a fake success.
      expect(
        find.textContaining('تصدیق سرور تک نہیں پہنچ سکی'),
        findsOneWidget,
      );
      expect(find.text('دوبارہ کوشش کریں'), findsOneWidget);

      // Retry re-attempts the RPC (still failing against the dummy
      // server) and the warning stays.
      await tester.tap(find.text('دوبارہ کوشش کریں'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('تصدیق سرور تک نہیں پہنچ سکی'),
        findsOneWidget,
      );

      // Exit is unblocked only after the change: the back affordance
      // returns and «جاری رکھیں» pops back to the previous screen.
      expect(find.byTooltip('واپس'), findsOneWidget);
      final continueButton = find.widgetWithText(OutlinedButton, 'جاری رکھیں');
      await tester.ensureVisible(continueButton);
      await tester.pumpAndSettle();
      await tester.tap(continueButton);
      await tester.pumpAndSettle();
      expect(find.text('open'), findsOneWidget);
    });

    testWidgets('short password is rejected (10-char floor intact)',
        (tester) async {
      await pumpForced(tester);

      await tester.enterText(newPasswordField(), 'short');
      await tester.enterText(confirmField(), 'short');
      await tester.ensureVisible(submitButton());
      await tester.pumpAndSettle();
      await tester.tap(submitButton());
      await tester.pump();

      expect(
          find.text('پاسورڈ کم از کم 10 حروف کا ہونا چاہیے'), findsOneWidget);
      expect(find.text('پاس ورڈ تبدیل ہو گیا'), findsNothing);
    });
  });
}
