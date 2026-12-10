// Guard widget tests (Phase 5).
//
// Widgets under test:
//   lib/core/widgets/permission_guard.dart
//
// Guards are presentation-only (RLS remains the enforcement); these tests
// pin the show/hide behavior.
//
// Wave 5D (REG-P3-047): RoleGuard/ScopeGuard were test-only widgets with no
// production callers (PermissionGuard is the live guard), so they were
// deleted along with their test groups here.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_permissions.dart';
import 'package:madrasa_360/core/widgets/permission_guard.dart';
import 'package:madrasa_360/providers/auth_provider.dart';

Widget _harness(ProviderContainer c, Widget child) => UncontrolledProviderScope(
      container: c,
      child: MaterialApp(home: Scaffold(body: child)),
    );

void main() {
  group('PermissionGuard', () {
    testWidgets('shows the child when the permission is held', (tester) async {
      final c = ProviderContainer(overrides: [
        userPermissionsProvider.overrideWithValue({AppPermissions.collectFees}),
      ]);
      addTearDown(c.dispose);

      await tester.pumpWidget(_harness(
        c,
        const PermissionGuard(
          permission: AppPermissions.collectFees,
          child: Text('فیس وصول کریں'),
        ),
      ));

      expect(find.text('فیس وصول کریں'), findsOneWidget);
    });

    testWidgets('hides the child when the permission is missing',
        (tester) async {
      final c = ProviderContainer(overrides: [
        userPermissionsProvider.overrideWithValue({}),
      ]);
      addTearDown(c.dispose);

      await tester.pumpWidget(_harness(
        c,
        const PermissionGuard(
          permission: AppPermissions.collectFees,
          child: Text('فیس وصول کریں'),
        ),
      ));

      expect(find.text('فیس وصول کریں'), findsNothing);
    });

    testWidgets('shows the fallback when the permission is missing',
        (tester) async {
      final c = ProviderContainer(overrides: [
        userPermissionsProvider.overrideWithValue({}),
      ]);
      addTearDown(c.dispose);

      await tester.pumpWidget(_harness(
        c,
        const PermissionGuard(
          permission: AppPermissions.collectFees,
          fallback: Text('رسائی نہیں'),
          child: Text('فیس وصول کریں'),
        ),
      ));

      expect(find.text('فیس وصول کریں'), findsNothing);
      expect(find.text('رسائی نہیں'), findsOneWidget);
    });
  });
}
