import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/observability/app_logger.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/design/m360.dart';
import '../../../core/services/tenant_context.dart';
import '../../../providers/auth_provider.dart';
import 'auth_routing.dart';
import 'change_password_screen.dart';
import 'login_screen.dart';
import 'set_new_password_screen.dart';

/// Auth gate — the app's cold-start entry point.
///
/// On launch it asks the auth provider to restore any persisted Supabase
/// session (honoring the "remember me" choice), showing a branded splash
/// meanwhile. Once the restore settles it renders the same destination the
/// login screen would navigate to ([postAuthDestination]):
///
///   platform admin     → platform console ([MasterAdminShell], guarded)
///   authenticated + home         → [AppShell]
///   authenticated + tenantPicker → [TenantPickerScreen]
///   authenticated + noAccess     → [NoAccessScreen]
///   anything else                → [LoginScreen]
///
/// REG-P3-056: before rendering the single-tenant direct-to-shell path
/// ([AuthRoute.home]) the gate checks the server-side
/// `must_change_password` flag (migration 059) and, when set, renders
/// [ChangePasswordScreen] in forced mode instead of the shell — the
/// same gate the tenant picker applies. The splash stays up until the
/// check settles so the shell never flashes first. Platform admins,
/// the picker route and logged-out users skip the check.
///
/// The gate only matters for cold start: after it renders [LoginScreen],
/// that screen's own pushReplacement flow takes over as before.
class AuthGate extends ConsumerStatefulWidget {
  const AuthGate({super.key});

  @override
  ConsumerState<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends ConsumerState<AuthGate> {
  bool _restoreDone = false;

  /// True once the forced-change check has settled (checked or skipped).
  bool _gateCheckDone = false;

  /// True when the signed-in user must change their password before
  /// entering the shell (single-tenant path only).
  bool _forceChange = false;

  @override
  void initState() {
    super.initState();
    // restoreSession() catches its own errors, but guard anyway: the gate
    // must never strand the user on the splash.
    ref.read(authProvider.notifier).restoreSession().then((_) async {
      if (!mounted) return;
      setState(() => _restoreDone = true);
      await _checkForceChange();
      if (!mounted) return;
      setState(() => _gateCheckDone = true);
    }).catchError((e) {
      AppLogger()
          .warning('AuthGate.initState: restoreSession failed', error: e);
      if (mounted) {
        setState(() {
          _restoreDone = true;
          _gateCheckDone = true;
        });
      }
    });
  }

  /// REG-P3-056: single-tenant direct-to-shell path only. Reads the
  /// server-side `must_change_password` flag; false on any failure, so
  /// a pre-059 server or an offline launch never strands the user.
  Future<void> _checkForceChange() async {
    final auth = ref.read(authProvider);
    if (!auth.isAuthenticated ||
        auth.isPlatformAdmin ||
        auth.route != AuthRoute.home) {
      return;
    }
    final tenantId = ref.read(currentTenantIdProvider);
    final userId = ref.read(currentUserProvider)?.id;
    if (tenantId == null || userId == null) return;
    if (await mustChangePassword(tenantId: tenantId, userId: userId)) {
      if (mounted) setState(() => _forceChange = true);
    }
  }

  /// Re-checks the flag after the forced change screen finishes. The
  /// change screen already called `clear_must_change_password()`; this
  /// is the second half of the gate — the shell renders only when the
  /// flag is actually clear.
  Future<bool> _onForcedChangeDone(BuildContext context) async {
    final tenantId = ref.read(currentTenantIdProvider);
    final userId = ref.read(currentUserProvider)?.id;
    if (tenantId != null &&
        userId != null &&
        await mustChangePassword(tenantId: tenantId, userId: userId)) {
      if (context.mounted) {
        showM360SnackBar(
          context,
          'پاس ورڈ کی تبدیلی کی تصدیق نہیں ہو سکی — دوبارہ کوشش کریں',
          isError: true,
        );
      }
      return false;
    }
    if (mounted) setState(() => _forceChange = false);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    if (!_restoreDone || !_gateCheckDone) return const _Splash();

    // SEC-H13: password-recovery mode takes precedence over every other
    // route — the user must set a new password before entering the app.
    if (ref.watch(passwordRecoveryModeProvider)) {
      return const SetNewPasswordScreen();
    }
    final auth = ref.watch(authProvider);
    if (!auth.isAuthenticated) return const LoginScreen();
    // REG-P3-056: flagged single-tenant user goes to the forced change
    // screen, never directly to the shell.
    if (_forceChange) {
      return ChangePasswordScreen(
        forced: true,
        onDone: _onForcedChangeDone,
      );
    }
    // Single routing decision shared with the login screen: platform
    // admins go directly to the platform console.
    return postAuthDestination(auth) ?? const LoginScreen();
  }
}

/// Minimal branded splash shown while the session restore settles.
class _Splash extends StatelessWidget {
  const _Splash();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [AppColors.primary, AppColors.primaryDark],
          ),
        ),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'مدرسہ 360',
                style: AppTypography.headingLarge.copyWith(
                  color: AppColors.surface,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 24),
              const CircularProgressIndicator(color: AppColors.surface),
            ],
          ),
        ),
      ),
    );
  }
}
