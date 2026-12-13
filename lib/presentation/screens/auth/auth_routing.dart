import 'package:flutter/material.dart';

import '../../../core/observability/app_logger.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/widgets/master_admin_guard.dart';
import '../../../providers/auth_provider.dart';
import '../master_admin/master_admin_shell.dart';
import '../../shell/app_shell.dart';
import 'no_access_screen.dart';
import 'suspended_screen.dart';
import 'tenant_picker_screen.dart';

/// REG-P3-056: reads the server-side `must_change_password` flag for the
/// signed-in user's membership in [tenantId] (migration 059).
///
/// Readable under the existing "users read own memberships" policy
/// (user_id = auth.uid()). False on any failure — unknown column on a
/// pre-059 server, offline, or no signed-in user — so gates using it are
/// inert until 059 is applied live and never strand an offline user.
///
/// Shared by the tenant picker, [AuthGate] and the login screen so the
/// single-tenant direct-to-shell path gets the same gate as the
/// multi-tenant picker path.
Future<bool> mustChangePassword({
  required String tenantId,
  required String userId,
}) async {
  try {
    final row = await SupabaseService.client
        .from('tenant_memberships')
        .select('must_change_password')
        .eq('tenant_id', tenantId)
        .eq('user_id', userId)
        .maybeSingle()
        .timeout(const Duration(seconds: 8));
    return row?['must_change_password'] == true;
  } catch (e) {
    AppLogger().warning('mustChangePassword failed', error: e);
    return false;
  }
}

/// Post-authentication destination for a signed-in user.
///
/// Platform admins (a row in `platform_admins` OR in `super_admins`,
/// mirrored from [AuthState.isPlatformAdmin]) go DIRECTLY to the guarded
/// platform console — never to a tenant dashboard, the tenant picker, or
/// NoAccess, no matter how many tenant memberships they hold.
///
/// Returns null for [AuthRoute.login], which cannot occur for an
/// authenticated user; callers fall back to staying put.
Widget? postAuthDestination(AuthState auth) {
  // Super admin / platform admin: straight to the platform console.
  // MasterAdminGuard re-verifies against the server and fails closed.
  if (auth.isPlatformAdmin) {
    return const MasterAdminGuard(child: MasterAdminShell());
  }
  switch (auth.route) {
    case AuthRoute.home:
      return const AppShell();
    case AuthRoute.tenantPicker:
      return const TenantPickerScreen();
    case AuthRoute.noAccess:
      return const NoAccessScreen();
    case AuthRoute.suspended:
      // REG-P2-016: the tenant the user would enter is suspended/expired
      // (or otherwise denied by check_tenant_access) — show the
      // suspended-state screen, never the shell.
      return const SuspendedScreen();
    case AuthRoute.login:
      return null;
  }
}
