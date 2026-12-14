import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;
import '../core/observability/app_logger.dart';
import '../data/repositories/auth_repository.dart';
import '../data/delegation_repository.dart';
import '../core/errors/app_exceptions.dart';
import '../core/errors/error_boundary.dart';
import '../core/security/secure_wipe.dart';
import '../data/local/database_provider.dart';
import '../core/services/authorization_service.dart';
import '../core/services/permission_service.dart';
import '../core/services/role_service.dart';
import '../core/services/storage_service.dart';
import '../core/services/supabase_service.dart';
import '../core/services/tenant_context.dart';

// Re-export for convenience so screens don't need a separate import.
// (Directives must precede all declarations in this file.)
export '../data/repositories/auth_repository.dart' show AppUser, UserRole;
part 'auth_state.dart';
part 'auth_backoff.dart';
part 'auth_permissions.dart';

// ─────────────────────────────────────────────────────────────
// "Remember me" contract (login screen ⇄ auth gate ⇄ cold start)
//
// The Supabase SDK persists the session on-device by default; the auth
// gate restores it on cold start so the user is not asked for credentials
// every launch. The checkbox on the login screen controls this:
//
//   auth_remember_me = true   (default) → restore the session on next launch
//   auth_remember_me = false            → sign the persisted session out on
//                                          next launch and show the login form
//
// Only the e-mail is ever remembered in prefs — never the password.
// OS-level password autofill is enabled via autofillHints on the fields.
// ─────────────────────────────────────────────────────────────

/// Whether the last login asked to stay signed in across restarts.
const kRememberMeKey = 'auth_remember_me';

/// E-mail to pre-fill on the login form (saved only when remembered).
const kRememberedEmailKey = 'auth_remembered_email';

/// Last signed-in user id — used to detect an account switch without a
/// clean sign-out first (SEC-H12 backstop). Kept across session expiry /
/// cold start (SYNC-C1: those never wipe) so the switch check in
/// `_handleSignedIn` can wipe-or-quarantine before wiring the new user;
/// removed only by an explicit, confirmed logout.
const kLastUserIdKey = 'auth_last_user_id';

/// Consecutive failed login attempts (progressive client-side backoff).
const kLoginFailCountKey = 'auth_login_fail_count';
const kLoginFailAtKey = 'auth_login_fail_at_ms';

/// تصدیق کی حالت کا انتظام
/// Authentication State Management (Supabase) — Phase 3
///
/// Post-login routing is decided here, not in screens:
///   - 0 active memberships → [AuthRoute.noAccess]
///       (unless the user is a platform admin → [AuthRoute.home])
///   - exactly 1 membership → [AuthRoute.home] (tenant auto-selected)
///   - >1 memberships → [AuthRoute.tenantPicker]
/// Session expiry surfaces as SIGNED_OUT → route falls back to login.

// ─────────────────────────────────────────────────────────────
// AuthNotifier
// ─────────────────────────────────────────────────────────────

class AuthNotifier extends StateNotifier<AuthState> {
  final Ref _ref;
  late final AuthRepository _repo;
  StreamSubscription<sb.AuthState>? _authSub;

  /// SYNC-C1: true only between an explicit [logout] tap and the first
  /// `_handleSignedOut` that consumes it (the SIGNED_OUT event and
  /// [logout]'s finally race; whichever runs first wipes, the second
  /// is a no-op). Session expiry / cold start never set this, so they
  /// never wipe the local database or its unsynced queue.
  bool _explicitLogoutPending = false;

  AuthNotifier(this._ref) : super(AuthState.initial()) {
    _repo = _ref.read(authRepositoryProvider);
    _init();
  }

  @override
  void dispose() {
    _authSub?.cancel();
    super.dispose();
  }

  // ── Cold-start session restore ───────────────────────────────

  /// Restore a persisted Supabase session on app launch (called once by
  /// the auth gate). Honors the "remember me" choice made at login:
  /// when the user unchecked it, the persisted session is signed out
  /// instead of restored, so the next launch shows the login form.
  Future<void> restoreSession() async {
    try {
      final remember =
          StorageService.getBool(kRememberMeKey, defaultValue: true) ?? true;
      if (!remember) {
        // SYNC-C1: honoring "don't remember me" ends the SESSION, it
        // does not destroy offline work. No wipe here — the data stays
        // for the same user's next login, and an explicit logout (with
        // the unsynced-work warning) is what wipes.
        await _repo.signOut();
        await _handleSignedOut();
        return;
      }
      if (_repo.isSignedIn) {
        // The SIGNED_IN event may also fire for the restored session;
        // _handleSignedIn is idempotent. PERF-H1: hard deadline —
        // the splash must never hang forever on a stalled chain;
        // on timeout the user lands on login with an honest error
        // (and a late-completing wiring still recovers the route).
        await _handleSignedIn().timeout(const Duration(seconds: 30));
      } else {
        await _handleSignedOut();
      }
    } on TimeoutException catch (e, st) {
      ErrorBoundary.handleErrorSimple(e, st, tag: 'auth/restore-timeout');
      state = AuthState.error(
          'جواب میں تاخیر ہوئی — انٹرنیٹ چیک کر کے دوبارہ کوشش کریں');
    } catch (e, st) {
      ErrorBoundary.handleErrorSimple(e, st, tag: 'auth/restore-session');
      await _handleSignedOut();
    }
  }

  // ── Sign in ──────────────────────────────────────────────────

  /// Sign in with [email] + [password].
  /// On success wires the tenant context and computes [AuthState.route].
  ///
  /// Progressive client-side backoff (SEC-H8): after consecutive failures
  /// the attempt is delayed locally (2s, 4s, 8s … capped at 30s) to slow
  /// credential-stuffing without punishing legitimate typos.
  Future<bool> login({
    required String email,
    required String password,
  }) async {
    try {
      state = AuthState.loading();
      final wait = await _loginBackoffDelay();
      if (wait > Duration.zero) {
        state = AuthState.error(
          'بہت زیادہ ناکام کوششیں — براہ کرم ${wait.inSeconds} سیکنڈ بعد دوبارہ کوشش کریں',
        );
        return false;
      }
      await _repo.signIn(email: email, password: password);
      await _recordLoginSuccess();
      // The SIGNED_IN event will also fire; _handleSignedIn is idempotent.
      await _handleSignedIn().timeout(const Duration(seconds: 30));
      return state.isAuthenticated;
    } on AppException catch (e, st) {
      // Phase 7: classify (already typed) + log + health counter via the
      // error boundary; the returned message is the same safe Urdu string.
      await _recordLoginFailure();
      final message = ErrorBoundary.handleErrorSimple(e, st, tag: 'auth/login');
      state = AuthState.error(message);
      return false;
    } catch (e, st) {
      await _recordLoginFailure();
      final message = ErrorBoundary.handleErrorSimple(e, st, tag: 'auth/login');
      state = AuthState.error(message);
      return false;
    }
  }

  /// Seconds to wait before the next login attempt given [failures]
  /// consecutive failures. Pure function — unit-tested.
  /// 0-1 failures → no delay; then 2, 4, 8, 16, capped at 30.
  static int backoffSecondsForFailures(int failures) {
    if (failures < 2) return 0;
    // Cap the exponent before shifting: 2^5 = 32 already exceeds the cap,
    // and shifting by >= 64 is undefined/0 on 64-bit ints.
    if (failures > 6) return 30;
    var delay = 1 << (failures - 1); // 2, 4, 8, 16, 32
    if (delay > 30) delay = 30;
    return delay;
  }

  // ── Sign out ─────────────────────────────────────────────────

  /// Explicit, user-confirmed sign out: revoke the Supabase session,
  /// wipe local tenant data (SEC-H12; backups/logs preserved), clear
  /// tenant context, and reset state.
  ///
  /// Callers in the UI must go through the logout guard
  /// (`guardedLogout`) first: when unsynced work exists it warns with
  /// the count and offers sync-now / logout-anyway / cancel, so this
  /// wipe is never a surprise (SYNC-C1).
  Future<void> logout() async {
    _explicitLogoutPending = true;
    try {
      await _repo.signOut();
    } catch (e, st) {
      ErrorBoundary.handleErrorSimple(e, st, tag: 'auth/logout');
    } finally {
      // SIGNED_OUT event will also fire; the first _handleSignedOut
      // consumes _explicitLogoutPending and wipes, the second no-ops.
      await _handleSignedOut();
    }
  }

  /// End the session WITHOUT wiping local data — for a dead/expired
  /// session discovered programmatically (e.g. the sync re-auth banner
  /// when the refresh token is gone). The user lands on the login
  /// screen and their offline work stays for the next login (SYNC-C1).
  Future<void> signOutWithoutWipe() async {
    try {
      await _repo.signOut();
    } catch (e, st) {
      ErrorBoundary.handleErrorSimple(e, st, tag: 'auth/signout-no-wipe');
    } finally {
      await _handleSignedOut();
    }
  }

  // ── Password reset / account recovery ────────────────────────

  /// Send a password-reset email. Throws typed [AppException]s —
  /// the caller (forgot-password screen) shows the message.
  Future<void> sendPasswordReset(String email) =>
      _repo.sendPasswordReset(email: email);

  // ── Tenant selection (multi-tenant users) ────────────────────

  /// Switch to [tenantId] and move the route to [AuthRoute.home].
  /// [TenantContext.switchTenant] persists the choice and reloads the
  /// effective permission set for the new tenant (Phase 5).
  ///
  /// REG-P2-016 — tenant-select suspension gate: `check_tenant_access` is
  /// consulted BEFORE switching. When it definitively denies the tenant
  /// (suspended / expired / not found / forbidden) the switch never
  /// happens, the active tenant is cleared, the route becomes
  /// [AuthRoute.suspended], and this returns false — the caller must show
  /// the suspended-state screen instead of the shell. Returns true when
  /// the tenant was entered. An unknown answer (RPC/network failure)
  /// proceeds as before (offline tolerance; RLS enforces server-side).
  Future<bool> selectTenant(String tenantId) async {
    final access = await _checkTenantAccess(tenantId);
    if (access != null && !access.allowed) {
      List<TenantMembership> memberships = <TenantMembership>[];
      try {
        memberships = await _ref.read(tenantMembershipsProvider.future);
      } catch (e) {
        AppLogger().warning('AuthNotifier.selectTenant failed', error: e);
        // Offline: tenant name / alternatives are best-effort only.
      }
      try {
        await _ref.read(activeTenantIdProvider.notifier).clear();
      } catch (e, st) {
        ErrorBoundary.handleErrorSimple(e, st, tag: 'auth/suspend-clear');
      }
      final user = state.user;
      if (user == null) {
        // Defensive: the picker is only reached post-login in production,
        // but the suspended route must still be set even if no user is
        // cached — the screen only reads the suspension fields.
        state = state.copyWith(
          route: AuthRoute.suspended,
          suspension: access,
          suspendedTenantName: _tenantNameFor(memberships, tenantId),
          suspendedHasAlternatives: memberships.length > 1,
        );
        return false;
      }
      state = AuthState.suspended(
        user,
        state.permissions,
        access: access,
        tenantName: _tenantNameFor(memberships, tenantId),
        hasAlternatives: memberships.length > 1,
      );
      return false;
    }
    await _ref.read(activeTenantIdProvider.notifier).switchTenant(tenantId);
    // Rebuild (not copyWith) so a previous suspension's fields are
    // cleared when the user enters a different, allowed tenant.
    final user = state.user;
    if (user != null) {
      state = AuthState.authenticated(
        user,
        state.permissions,
        route: AuthRoute.home,
        isPlatformAdmin: state.isPlatformAdmin,
      );
    } else {
      state = state.copyWith(route: AuthRoute.home);
    }
    return true;
  }

  /// Re-loads the effective permission set for the current active tenant
  /// into [AuthState.permissions]. Called after tenant switches and on
  /// session refreshes. No-op when signed out or when no tenant is active.
  Future<void> refreshPermissions() async {
    final tenantId = _ref.read(activeTenantIdProvider);
    final user = state.user;
    if (tenantId == null || user == null) return;
    List<TenantMembership> memberships = <TenantMembership>[];
    try {
      memberships = await _ref.read(tenantMembershipsProvider.future);
    } catch (e) {
      AppLogger().warning('AuthNotifier.refreshPermissions failed', error: e);
      // Offline: fall through with no memberships — AuthorizationService
      // falls back to the persisted cache / static role defaults.
    }
    final perms = await _loadPermissionsForActiveTenant(
      tenantId: tenantId,
      memberships: memberships,
      isPlatformAdmin: state.isPlatformAdmin,
    );
    if (!mounted) return;
    state = state.copyWith(
      permissions: perms,
      user: user.copyWith(permissions: perms),
    );
  }

  /// Clear a displayed error message.
  void clearError() => state = state.copyWith(errorMessage: null);

  // ── Internals ────────────────────────────────────────────────

  /// Routing decision per the multi-tenant spec.
  AuthRoute _resolveRoute({
    required List<TenantMembership> memberships,
    required bool isPlatformAdmin,
    required bool tenantLoadOk,
  }) {
    if (memberships.isEmpty) {
      if (isPlatformAdmin) return AuthRoute.home; // master admin route
      if (!tenantLoadOk) {
        // Tenant list failed to load (e.g. offline): if a tenant was
        // previously restored, let the user in rather than locking them out.
        final restored = _ref.read(activeTenantIdProvider);
        if (restored != null) return AuthRoute.home;
      }
      return AuthRoute.noAccess;
    }
    if (memberships.length == 1) {
      return AuthRoute.home; // auto-selected by init()
    }
    return AuthRoute.tenantPicker;
  }

  /// Leaves password-recovery mode (after the new password is set or the
  /// flow is abandoned) so the auth gate returns to normal routing.
  void completePasswordRecovery() {
    _ref.read(passwordRecoveryModeProvider.notifier).state = false;
  }

  /// Listen to Supabase auth state.
  /// Handles: cold-start session restore (SIGNED_IN fires on restore),
  /// token refresh, and session expiry (failed refresh → SIGNED_OUT).
  ///
  /// The stream can also carry ERRORS: gotrue reports a failed background
  /// token refresh (e.g. no DNS / no internet at launch) via
  /// [Stream.addError] on its broadcast auth-state stream. Without an
  /// [onError] handler such an error becomes an unhandled async error and
  /// crashes the app to the CrashScreen — even though the persisted
  /// session is still perfectly usable offline. The handler below logs
  /// the failure and keeps the existing state; a truly dead session
  /// still arrives as a SIGNED_OUT event.
  void _init() {
    _authSub = _repo.authStateChanges.listen(
      (event) async {
        switch (event.event) {
          case sb.AuthChangeEvent.signedIn:
            // Full post-login wiring (idempotent — safe if login() also ran it).
            await _handleSignedIn();
            break;
          case sb.AuthChangeEvent.passwordRecovery:
            // Recovery link opened: the SDK established a recovery session.
            // Show the set-new-password screen instead of normal post-login
            // routing (SEC-H13).
            _ref.read(passwordRecoveryModeProvider.notifier).state = true;
            break;
          case sb.AuthChangeEvent.tokenRefreshed:
          case sb.AuthChangeEvent.userUpdated:
            // Session still valid — just refresh the user/permissions.
            await _refreshSessionUser();
            break;
          case sb.AuthChangeEvent.signedOut:
            // Includes expired/revoked refresh tokens. SYNC-C1: this
            // wipes ONLY when an explicit logout() is in flight;
            // expiry keeps the local database and unsynced queue.
            await _handleSignedOut();
            break;
          default:
            break;
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        // Transient auth-infrastructure failure (DNS down, captive portal,
        // failed background token refresh). Must not sign the user out and
        // must not crash: the SDK retries the refresh on its next tick.
        ErrorBoundary.handleErrorSimple(
          error,
          stackTrace,
          tag: 'auth/state-stream',
        );
      },
    );
  }

  /// Full post-sign-in wiring: user → tenant context → permissions →
  /// memberships → platform-admin check → routing decision.
  ///
  /// Permissions are loaded AFTER the tenant context is initialized and
  /// are scoped to the active tenant (Phase 5 — audit §C3).
  Future<void> _handleSignedIn() async {
    try {
      final user = await _repo.getSessionUser();
      if (user == null) {
        await _handleSignedOut();
        return;
      }

      // SEC-H12 backstop + SYNC-C1: if a *different* user signed in
      // without a clean sign-out first (app killed, session expired),
      // the previous user's offline data must not leak into the new
      // session — but unsynced work must not be destroyed either.
      // Nothing unsynced → wipe as before. Unsynced queue/conflicts/
      // uploads (or an unknown count) → quarantine the database file
      // into the backups folder and start fresh; the login proceeds.
      final lastUserId = StorageService.getString(kLastUserIdKey);
      if (lastUserId != null && lastUserId != user.id) {
        UnsyncedWork? work;
        try {
          work = await countUnsyncedWork(_ref.read(appDatabaseProvider));
        } catch (e) {
          AppLogger().warning(
            '[Auth] unsynced count failed on account switch',
            error: e,
          );
        }
        var switchClean = true;
        switch (accountSwitchAction(work)) {
          case AccountSwitchAction.wipe:
            final outcome = await SecureWipe.wipeOnSignOut(_ref);
            if (!outcome.complete) {
              // WIN-H3: wipe half-failed (locked file). Fall back to
              // quarantine so the previous tenant's file leaves the
              // live path; if that fails too, keep the last-user
              // marker below so the next login retries instead of
              // the marker being overwritten and the leak forgotten.
              AppLogger().error(
                '[Auth] account-switch wipe incomplete: $outcome — '
                'falling back to quarantine',
              );
              final parked = await SecureWipe.quarantineOnAccountSwitch(
                _ref,
                previousUserId: lastUserId,
                unsyncedCount: work?.total,
              );
              switchClean = parked != null;
              if (parked != null) {
                await StorageService.saveString(
                  SecureWipe.quarantinePathKey,
                  parked,
                );
                await StorageService.saveInt(
                  SecureWipe.quarantineCountKey,
                  work?.total ?? -1,
                );
              }
            }
            break;
          case AccountSwitchAction.quarantine:
            final parked = await SecureWipe.quarantineOnAccountSwitch(
              _ref,
              previousUserId: lastUserId,
              unsyncedCount: work?.total,
            );
            if (parked != null) {
              await StorageService.saveString(
                SecureWipe.quarantinePathKey,
                parked,
              );
              await StorageService.saveInt(
                SecureWipe.quarantineCountKey,
                work?.total ?? -1,
              );
            } else {
              switchClean = false;
            }
            break;
        }
        if (!switchClean) {
          AppLogger().error(
            '[Auth] previous user data could not be wiped or '
            'quarantined; keeping last-user marker so the next '
            'login retries (WIN-H3)',
          );
        } else {
          await StorageService.saveString(kLastUserIdKey, user.id);
        }
      } else {
        await StorageService.saveString(kLastUserIdKey, user.id);
      }

      // PERF-H1: account-active check and tenant wiring are
      // independent — run them concurrently instead of serially on
      // the splash path. Both are internally time-bounded.
      final activeFuture = _checkAccountActive(user.id);
      final wiringFuture = () async {
        List<TenantMembership> ms = <TenantMembership>[];
        var admin = false;
        var ok = true;
        try {
          _ref.invalidate(tenantMembershipsProvider);
          await _ref.read(activeTenantIdProvider.notifier).init();
          ms = await _ref.read(tenantMembershipsProvider.future);
          admin = await _checkPlatformAdmin(user.id);
        } catch (e, st) {
          ok = false;
          ErrorBoundary.handleErrorSimple(e, st, tag: 'auth/tenant-wiring');
        }
        return (memberships: ms, isPlatformAdmin: admin, tenantLoadOk: ok);
      }();
      // SEC-M26: proactively refuse deactivated accounts on session
      // establish (restore or fresh login). Best-effort: on network/RLS
      // failure we keep the session (offline tolerance) — a server-side
      // ban still kills the session at the next token refresh.
      final active = await activeFuture;
      if (active == false) {
        // Local-only sign-out: the server session is already dead for
        // banned users (or dies at the next refresh). Going through the
        // SDK's signOut() would emit SIGNED_OUT asynchronously and race
        // the error message below, so the persisted session is removed
        // directly and _handleSignedOut() runs exactly once here.
        await SupabaseService.authStorage?.removePersistedSession();
        // Concurrent wiring may have set an active tenant already.
        await _ref.read(activeTenantIdProvider.notifier).clear();
        await _handleSignedOut();
        state = AuthState.error(
          'آپ کا اکاؤنٹ غیر فعال کر دیا گیا ہے — براہ کرم منتظم سے رابطہ کریں',
        );
        return;
      }

      // Phase 3 wiring (started concurrently above): memberships
      // were re-read after invalidating any stale signed-out cache,
      // so the routing decision never sees a cached empty list.
      // Tenant wiring failure must not fail the login itself (e.g.
      // flaky network): fall back to any previously restored tenant.
      final wiring = await wiringFuture;
      final memberships = wiring.memberships;
      final isPlatformAdmin = wiring.isPlatformAdmin;
      final tenantLoadOk = wiring.tenantLoadOk;

      final tenantId = _ref.read(activeTenantIdProvider);
      final perms = await _loadPermissionsForActiveTenant(
        tenantId: tenantId,
        memberships: memberships,
        isPlatformAdmin: isPlatformAdmin,
      );
      final userWithPerms = user.copyWith(permissions: perms);

      final route = _resolveRoute(
        memberships: memberships,
        isPlatformAdmin: isPlatformAdmin,
        tenantLoadOk: tenantLoadOk,
      );

      // REG-P2-016 — login-time suspension gate: when the resolved route
      // would enter a tenant (single-membership auto-select, or a
      // previously restored tenant when the list failed to load), ask
      // `check_tenant_access` first. A definitive denial shows the
      // suspended-state screen instead of the shell, and the suspended
      // tenant is cleared from the active-tenant slot so no data provider
      // can scope queries to it. An unknown answer (RPC/network failure,
      // null) keeps the previous behaviour — offline tolerance; RLS still
      // enforces suspension server-side. Platform admins are exempt: they
      // go to the platform console, never into a tenant. Multi-membership
      // users are gated at tenant-select ([selectTenant]).
      if (!isPlatformAdmin && route == AuthRoute.home && tenantId != null) {
        final access = await _checkTenantAccess(tenantId);
        if (access != null && !access.allowed) {
          await _ref.read(activeTenantIdProvider.notifier).clear();
          state = AuthState.suspended(
            userWithPerms,
            perms,
            access: access,
            tenantName: _tenantNameFor(memberships, tenantId),
            hasAlternatives: memberships.length > 1,
          );
          return;
        }
      }

      state = AuthState.authenticated(
        userWithPerms,
        perms,
        route: route,
        isPlatformAdmin: isPlatformAdmin,
      );
    } catch (e, st) {
      final message =
          ErrorBoundary.handleErrorSimple(e, st, tag: 'auth/session-load');
      state = AuthState.error(message);
    }
  }

  /// Lightweight refresh on TOKEN_REFRESHED / USER_UPDATED:
  /// update user + permissions, keep the current route.
  ///
  /// SEC-L34: platform-admin status is re-verified here (not just at
  /// sign-in) so a revoked admin loses console access at the next refresh.
  /// The check is tri-state: on network/RLS failure the previous value is
  /// kept (offline tolerance) — only a definitive "not admin" demotes.
  Future<void> _refreshSessionUser() async {
    try {
      final user = await _repo.getSessionUser();
      if (user == null) {
        await _handleSignedOut();
        return;
      }
      final adminStatus = await _checkPlatformAdminTriState(user.id);
      // AuthorizationService serves the in-memory set when the tenant has
      // not changed, so this stays cheap on every token refresh.
      await refreshPermissions();
      state = state.copyWith(
        user: user.copyWith(permissions: state.permissions),
        isAuthenticated: true,
        isPlatformAdmin: adminStatus ?? state.isPlatformAdmin,
      );
    } catch (e, st) {
      ErrorBoundary.handleErrorSimple(e, st, tag: 'auth/session-refresh');
      // Keep the existing state — a transient refresh failure must not
      // log the user out; a truly dead session arrives as SIGNED_OUT.
    }
  }

  /// Tear down everything tied to the session.
  ///
  /// SYNC-C1: the local database (and its unsynced sync queue,
  /// conflicts and pending uploads) is wiped ONLY when this sign-out
  /// is the explicit, guard-confirmed [logout]. Session expiry, a
  /// cold start without a session, "remember me" off, and a
  /// deactivated account all keep the data — the same user logging
  /// back in resumes exactly where they left off, and a different
  /// user triggers the wipe-or-quarantine check in `_handleSignedIn`.
  Future<void> _handleSignedOut() async {
    final explicitLogout = _explicitLogoutPending;
    _explicitLogoutPending = false;
    final wipe = shouldWipeOnSignedOut(explicitLogout: explicitLogout);
    final userId = state.user?.id;
    try {
      // Phase 5: drop in-memory authorization state and this user's
      // persisted offline permission cache (keyed per user, so a later
      // device user can never read it).
      _ref.read(authorizationServiceProvider).clearCache();
      _ref.read(roleServiceProvider).clearCache();
      if (userId != null) {
        await PermissionService.clearPersistedCache(userId);
        // Phase 8b: drop this user's cached delegation lists too.
        await DelegationRepository.clearDelegationCache(userId);
      }
      _ref.invalidate(tenantMembershipsProvider);
      if (wipe) {
        await _ref.read(activeTenantIdProvider.notifier).clear();
      }
      // No wipe: keep the active-tenant state + persisted choice so the
      // same user returns to the same tenant and its queue resumes.
      // While signed out the membership list is empty, so
      // currentTenantIdProvider is null and the sync engine stays off.
    } catch (e, st) {
      ErrorBoundary.handleErrorSimple(e, st, tag: 'auth/signout-cleanup');
    }
    if (wipe) {
      // SEC-H12: the offline database holds the tenant's full synced
      // dataset — close it, delete the file (+ WAL/SHM), clear caches
      // and preferences so the next device user inherits nothing.
      // Backups and logs are preserved (WIN-H3). Never blocks sign-out.
      try {
        final outcome = await SecureWipe.wipeOnSignOut(_ref);
        if (outcome.complete) {
          await StorageService.remove(kLastUserIdKey);
        } else {
          // WIN-H3: do not claim a clean sign-out. Keeping the
          // last-user marker makes the next different-user login
          // run the wipe/quarantine again instead of inheriting
          // whatever the locked files still hold.
          AppLogger().error(
            '[Auth] sign-out wipe INCOMPLETE: $outcome — last-user '
            'marker kept for retry on next login',
          );
        }
      } catch (e, st) {
        ErrorBoundary.handleErrorSimple(e, st, tag: 'auth/signout-wipe');
      }
    } else {
      AppLogger().info(
        '[Auth] session ended without wipe — local data kept for '
        'the next login (SYNC-C1)',
      );
    }
    state = AuthState.unauthenticated();
  }
}

// ─────────────────────────────────────────────────────────────
// Providers
// ─────────────────────────────────────────────────────────────

/// Repository provider — single instance shared across the app.
final authRepositoryProvider = Provider<AuthRepository>((ref) {
  return AuthRepository();
});

/// Main auth state provider.
final authProvider = StateNotifierProvider<AuthNotifier, AuthState>((ref) {
  return AuthNotifier(ref);
});

/// True while the app is in password-recovery mode: the user arrived via a
/// recovery link (PASSWORD_RECOVERY event) and must set a new password
/// before normal routing resumes (SEC-H13).
final passwordRecoveryModeProvider = StateProvider<bool>((ref) => false);

/// The post-login routing decision (login / noAccess / tenantPicker / home).
final authRouteProvider = Provider<AuthRoute>((ref) {
  return ref.watch(authProvider).route;
});

/// true when a valid session exists.
final isAuthenticatedProvider = Provider<bool>((ref) {
  return ref.watch(authProvider).isAuthenticated;
});

/// Current [AppUser], or null when signed out.
final currentUserProvider = Provider<AppUser?>((ref) {
  return ref.watch(authProvider).user;
});

// ─────────────────────────────────────────────────────────────
// Display name contract (profile screen ⇄ shell chips ⇄ dashboards)
//
// The profile screen persists the user's chosen name locally
// (SharedPreferences key [kLocalProfileNameKey]) — it is the name the
// user typed themselves, so it wins over everything else.
// [AppUser.name] falls back to the login email when the Supabase
// `profiles` row has no name; an email address must never be shown
// as a person's name, so email-like values are treated as "no name".
// ─────────────────────────────────────────────────────────────

/// SharedPreferences key for the locally-edited profile display name.
const kLocalProfileNameKey = 'profile_name';

/// The local profile display name, seeded from SharedPreferences at
/// startup (see main.dart's ProviderScope override) and updated by the
/// profile screen on save so every chip/greeting refreshes immediately.
final localProfileNameProvider = StateProvider<String>((ref) => '');

/// Resolved display name for UI: local profile edit first, then the
/// Supabase profile name (never an email address), then [fallback]
/// (e.g. 'مہمان') when nothing real is known.
final displayNameProvider = Provider.family<String, String>((ref, fallback) {
  final local = ref.watch(localProfileNameProvider).trim();
  if (local.isNotEmpty) return local;
  final authName = (ref.watch(currentUserProvider)?.name ?? '').trim();
  if (authName.isNotEmpty && !authName.contains('@')) return authName;
  return fallback;
});

/// Current [UserRole], or null when signed out.
final currentUserRoleProvider = Provider<UserRole?>((ref) {
  return ref.watch(authProvider).user?.role;
});

/// The current user's effective permission set for the ACTIVE tenant.
/// Watches [authProvider]; reloaded by [AuthorizationService] at sign-in,
/// on tenant switches, and on session refreshes (Phase 5).
final userPermissionsProvider = Provider<Set<String>>((ref) {
  return ref.watch(authProvider).permissions;
});

/// True when the signed-in user is a platform admin (`platform_admins`).
final isPlatformAdminProvider = Provider<bool>((ref) {
  return ref.watch(authProvider).isPlatformAdmin;
});

/// Returns true when the current user holds [permission] in the ACTIVE tenant.
/// Usage: `ref.watch(hasPermissionProvider('students.view'))`
final hasPermissionProvider = Provider.family<bool, String>((ref, permission) {
  return ref.watch(userPermissionsProvider).contains(permission);
});

/// Returns true when the current user holds ALL of the supplied permissions
/// in the ACTIVE tenant.
/// Usage: `ref.watch(hasAllPermissionsProvider({'students.create', 'students.edit'}))`
final hasAllPermissionsProvider =
    Provider.family<bool, Set<String>>((ref, required) {
  final perms = ref.watch(userPermissionsProvider);
  return required.every(perms.contains);
});
