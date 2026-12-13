/// سیشن ختم ہونے پر لاگ ان اسکرین پر واپسی (CODE-H1).
///
/// Root cause this fixes: [AuthGate] only exists at cold start. A fresh
/// login `pushReplacement`s it away, so afterwards NOTHING watched the
/// auth state for navigation — shell logout (and session expiry via
/// SIGNED_OUT) killed the session but left the shell and its cached
/// tenant records on screen, stranded with no way back to login.
///
/// Every post-login shell wraps its body in [SessionLossNavigator]:
/// when the auth state transitions authenticated → not authenticated
/// (explicit logout, expiry/revocation, deactivated account — every
/// path ends in `AuthState.unauthenticated()` / `.error()`), it clears
/// the whole route stack to [LoginScreen] so no cached tenant data
/// stays visible. It deliberately does NOT fire on the initial state:
/// shells are only entered authenticated, and widget tests pump them
/// signed-out. The [NavigatorState] is captured at fire time and used
/// post-frame even if this subtree has unmounted: when the shell sits
/// inside [AuthGate] (cold-start restore) the gate rebuilds its own
/// route to [LoginScreen], but routes PUSHED above it (detail screens
/// with cached records) would otherwise stay on top, stranded. The
/// stack clear removes those too and leaves exactly one login route;
/// a fresh login from there re-applies the MFA / forced-change gates
/// in the login screen's own flow.
///
/// This widget never touches local data: whether the database is wiped
/// (explicit, guard-confirmed logout) or kept (expiry, SYNC-C1) is
/// decided by `AuthNotifier` before the state flips.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/auth_provider.dart';
import 'login_screen.dart';

/// True when an auth-state change means "the session just ended while
/// a shell was on screen" and the user must land on the login screen.
/// Pure — unit-tested.
bool shouldNavigateToLoginOnAuthChange(AuthState? previous, AuthState next) =>
    (previous?.isAuthenticated ?? false) && !next.isAuthenticated;

/// Clears the route stack to [LoginScreen]. Shared by the shells'
/// explicit-logout fallbacks so every path lands the same way and no
/// pushed screen (with cached tenant data) survives above login.
void navigateToLogin(BuildContext context) {
  Navigator.of(context).pushAndRemoveUntil(
    MaterialPageRoute(builder: (_) => const LoginScreen()),
    (route) => false,
  );
}

/// Wraps a post-login shell; navigates to login on session loss.
class SessionLossNavigator extends ConsumerStatefulWidget {
  const SessionLossNavigator({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<SessionLossNavigator> createState() =>
      _SessionLossNavigatorState();
}

class _SessionLossNavigatorState extends ConsumerState<SessionLossNavigator> {
  /// One navigation per mount: the stack is cleared to login, so a
  /// second fire (logout's SIGNED_OUT event racing its finally) must
  /// not stack another login route.
  bool _navigated = false;

  @override
  Widget build(BuildContext context) {
    ref.listen<AuthState>(authProvider, (previous, next) {
      if (_navigated || !shouldNavigateToLoginOnAuthChange(previous, next)) {
        return;
      }
      _navigated = true;
      // Capture the navigator now: an AuthGate ancestor may unmount
      // this subtree in the same frame (rebuilding to login itself),
      // but pushed routes above it must still be cleared.
      final navigator = Navigator.of(context);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!navigator.mounted) return;
        navigator.pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const LoginScreen()),
          (route) => false,
        );
      });
    });
    return widget.child;
  }
}
