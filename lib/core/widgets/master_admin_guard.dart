/// پلیٹ فارم ایڈمن گارڈ
/// Master Admin Guard — gates the /master route behind platform_admins.
///
/// A user is granted access iff a row exists in `public.platform_admins`
/// for their auth uid (role ∈ platform_owner | platform_support), or a row
/// exists in `public.super_admins` (super admins count as platform_owner).
///
/// RLS NOTE (checked 2026-09-25 against supabase/migrations/004_memberships.sql):
/// platform_admins has ONE policy, "platform admins only" (FOR ALL USING
/// public.is_platform_admin()). There is NO dedicated self-read policy, but
/// the guard still works: a platform admin's own SELECT passes the policy
/// (is_platform_admin() is SECURITY DEFINER and returns true for them), while
/// everyone else gets zero rows — which is exactly the deny case. The guard
/// FAILS CLOSED: any error, null user, or missing row → access denied.
/// If Worker 4 ever replaces the policy set, this guard keeps denying until
/// a platform admin can read their own row again.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../presentation/screens/auth/logout_guard.dart';
import '../../presentation/screens/auth/session_loss_navigator.dart';
import '../constants/app_colors.dart';
import '../design/m360_buttons.dart';
import '../constants/app_typography.dart';
import '../observability/app_logger.dart';
import 'loading_widget.dart';

/// Returns the caller's platform role ('platform_owner' | 'platform_support')
/// or null when the caller is not a platform admin. Fails closed on error.
/// Super admins (public.super_admins, migration 023) count as
/// 'platform_owner' even without a platform_admins row.
Future<String?> fetchPlatformAdminRole() async {
  try {
    final client = Supabase.instance.client;
    final uid = client.auth.currentUser?.id;
    if (uid == null) return null;

    final row = await client
        .from('platform_admins')
        .select('role')
        .eq('user_id', uid)
        .maybeSingle();

    final role = row?['role'] as String?;
    if (role == 'platform_owner' || role == 'platform_support') {
      return role;
    }
    final superRow = await client
        .from('super_admins')
        .select('user_id')
        .eq('user_id', uid)
        .maybeSingle();
    if (superRow != null) return 'platform_owner';
    return null;
  } catch (e) {
    AppLogger().warning('fetchPlatformAdminRole failed', error: e);
    // Fail closed: any RLS/network/parse error means "not a platform admin".
    return null;
  }
}

/// Wraps the Master Admin section. Shows a loader, then either [child]
/// (platform admin) or an access-denied panel with sign-out.
class MasterAdminGuard extends ConsumerStatefulWidget {
  final Widget child;

  const MasterAdminGuard({super.key, required this.child});

  @override
  ConsumerState<MasterAdminGuard> createState() => _MasterAdminGuardState();
}

class _MasterAdminGuardState extends ConsumerState<MasterAdminGuard> {
  late final Future<String?> _roleFuture;

  @override
  void initState() {
    super.initState();
    _roleFuture = fetchPlatformAdminRole();
  }

  /// CODE-H1: sign-out goes through the same guarded flow as every
  /// other screen. The previous raw `Supabase.auth.signOut()` left
  /// `authProvider` still authenticated, skipped the SYNC-C1
  /// unsynced-work warning and the explicit-logout wipe, and relied
  /// on this one navigation to hide the stale session. One tap when
  /// all synced; unsynced work still warns first.
  Future<void> _signOut(BuildContext context) async {
    final loggedOut =
        await guardedLogout(context, ref, confirmWhenClean: false);
    if (!loggedOut || !context.mounted) return;
    navigateToLogin(context);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<String?>(
      future: _roleFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Scaffold(
            body: LoadingWidget(message: 'اجازت کی جانچ ہو رہی ہے…'),
          );
        }

        final role = snapshot.data;
        if (role == null) {
          return Scaffold(
            appBar: AppBar(title: const Text('پلیٹ فارم ایڈمن')),
            body: Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.block,
                      size: 72,
                      color: context.fg(AppColors.error),
                    ),
                    const SizedBox(height: 20),
                    Text(
                      'رسائی نہیں ہے',
                      style: AppTypography.headingMedium.copyWith(
                        color: context.fg(AppColors.error),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'یہ حصہ صرف پلیٹ فارم آپریٹرز کے لیے ہے۔',
                      textAlign: TextAlign.center,
                      style: AppTypography.bodyMedium.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 28),
                    M360PrimaryButton(
                      label: 'لاگ آؤٹ',
                      icon: Icons.logout,
                      onPressed: () => _signOut(context),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        return widget.child;
      },
    );
  }
}
