/// Profile role badge — phone-check regression (REG: role pill).
///
/// A user with NO profiles row and NO membership in the active tenant
/// showed "استاد" on the profile screen while the dashboard showed
/// "مہمان" for the same user. The cause: the profile badge fell back to
/// `user?.role.name`, and the [AppUser] factory defaults a missing
/// profiles row to `UserRole.teacher` (pinned by
/// test/unit/app_user_role_source_test.dart as part of the SEC-H15
/// contract — the factory default is NOT changed here).
///
/// The fix: the badge uses the membership role keys only, and shows
/// "مہمان" when there are none. This test proves both halves:
/// * teacher-with-no-membership → "مہمان", and "استاد" appears nowhere;
/// * teacher-with-membership (role key `teacher`) → "استاد" (the
///   legitimate teacher case is preserved).

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/services/role_service.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/presentation/screens/common/profile_screen.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/tenant_branding_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// The user as the factory builds one with NO profiles row: role
/// defaults to `teacher` (see `AppUser.fromSupabase`).
const _guestUser = AppUser(
  id: 'u-guest',
  email: 'guest@example.com',
  name: '',
  role: UserRole.teacher,
);

Widget _rtlApp(Widget child) => MaterialApp(
      home: child,
      builder: (context, c) => Directionality(
        textDirection: TextDirection.rtl,
        child: c!,
      ),
    );

ProviderScope _scope({required List<String> roleKeys, required Widget child}) =>
    ProviderScope(
      overrides: [
        currentTenantIdProvider.overrideWithValue('tenant-test'),
        userPermissionsProvider.overrideWithValue(const {
          'roles.assign',
          'users.view',
        }),
        currentUserProvider.overrideWithValue(_guestUser),
        activeRoleKeysProvider.overrideWithValue(roleKeys),
        tenantBrandingProvider
            .overrideWith((ref) => Future.value(TenantBranding.fallback())),
      ],
      child: _rtlApp(child),
    );

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'http://127.0.0.1:54321',
      publishableKey: 'widget-test-anon-key',
    );
  });

  group('Profile role badge with no profiles row', () {
    testWidgets('no membership → "مہمان", never "استاد"', (tester) async {
      await tester.pumpWidget(
        _scope(roleKeys: const [], child: const ProfileScreen()),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(find.text('مہمان'), findsWidgets);
      expect(find.text('استاد'), findsNothing);
    });

    testWidgets('membership role key "teacher" → "استاد"', (tester) async {
      await tester.pumpWidget(
        _scope(roleKeys: const ['teacher'], child: const ProfileScreen()),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(find.text('استاد'), findsWidgets);
    });
  });
}
