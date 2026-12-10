part of 'auth_provider.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from auth_provider.dart; behaviour unchanged.

// ─────────────────────────────────────────────────────────────
// AuthRoute — post-login routing decision
// ─────────────────────────────────────────────────────────────

enum AuthRoute {
  /// Not signed in — show the login screen.
  login,

  /// Signed in but the account has no institution access.
  noAccess,

  /// Signed in with several institutions — let the user pick one.
  tenantPicker,

  /// Signed in with an active tenant (or platform admin) — go to the app.
  home,

  /// Signed in, but the tenant the user would enter is suspended/expired
  /// (or otherwise denied by `check_tenant_access`) — show the
  /// suspended-state screen instead of entering the shell (REG-P2-016).
  suspended,
}

// ─────────────────────────────────────────────────────────────
// AuthState
// ─────────────────────────────────────────────────────────────

class AuthState {
  final AppUser? user;
  final bool isLoading;
  final String? errorMessage;
  final bool isAuthenticated;

  /// The resolved permission codes for the ACTIVE tenant.
  /// Populated at sign-in and reloaded on every tenant switch by
  /// [AuthorizationService] (via `get_my_permissions_detailed`).
  final Set<String> permissions;

  /// Where the UI should navigate after the auth state settles.
  final AuthRoute route;

  /// True when the user has a row in `platform_admins` or `super_admins`.
  /// Platform admins with zero tenant memberships still get [AuthRoute.home]
  /// (master admin area) instead of [AuthRoute.noAccess].
  final bool isPlatformAdmin;

  /// The `check_tenant_access` answer that blocked entry (REG-P2-016).
  /// Non-null only when [route] is [AuthRoute.suspended]; the suspended
  /// screen renders its reason / admin message / expiry from this.
  final TenantAccess? suspension;

  /// Display name of the suspended tenant, when known (from the
  /// membership list). Null when the name could not be resolved.
  final String? suspendedTenantName;

  /// True when the user holds other memberships besides the suspended
  /// tenant — the suspended screen then offers "choose another
  /// institution" instead of only signing out.
  final bool suspendedHasAlternatives;

  const AuthState({
    this.user,
    this.isLoading = false,
    this.errorMessage,
    this.isAuthenticated = false,
    this.permissions = const {},
    this.route = AuthRoute.login,
    this.isPlatformAdmin = false,
    this.suspension,
    this.suspendedTenantName,
    this.suspendedHasAlternatives = false,
  });

  AuthState copyWith({
    AppUser? user,
    bool? isLoading,
    String? errorMessage,
    bool? isAuthenticated,
    Set<String>? permissions,
    AuthRoute? route,
    bool? isPlatformAdmin,
    TenantAccess? suspension,
    String? suspendedTenantName,
    bool? suspendedHasAlternatives,
  }) {
    return AuthState(
      user: user ?? this.user,
      isLoading: isLoading ?? this.isLoading,
      errorMessage: errorMessage,
      isAuthenticated: isAuthenticated ?? this.isAuthenticated,
      permissions: permissions ?? this.permissions,
      route: route ?? this.route,
      isPlatformAdmin: isPlatformAdmin ?? this.isPlatformAdmin,
      suspension: suspension ?? this.suspension,
      suspendedTenantName: suspendedTenantName ?? this.suspendedTenantName,
      suspendedHasAlternatives:
          suspendedHasAlternatives ?? this.suspendedHasAlternatives,
    );
  }

  factory AuthState.initial() => const AuthState();

  factory AuthState.authenticated(
    AppUser user,
    Set<String> perms, {
    AuthRoute route = AuthRoute.home,
    bool isPlatformAdmin = false,
  }) =>
      AuthState(
        user: user,
        isAuthenticated: true,
        permissions: perms,
        route: route,
        isPlatformAdmin: isPlatformAdmin,
      );

  /// Authenticated, but the tenant the user would enter is denied by
  /// `check_tenant_access` (suspended / expired / not found / forbidden).
  /// The user stays signed in — the suspended screen offers another
  /// institution or sign-out; the shell is never entered (REG-P2-016).
  factory AuthState.suspended(
    AppUser user,
    Set<String> perms, {
    required TenantAccess access,
    String? tenantName,
    bool hasAlternatives = false,
  }) =>
      AuthState(
        user: user,
        isAuthenticated: true,
        permissions: perms,
        route: AuthRoute.suspended,
        suspension: access,
        suspendedTenantName: tenantName,
        suspendedHasAlternatives: hasAlternatives,
      );

  factory AuthState.unauthenticated() =>
      const AuthState(isAuthenticated: false, route: AuthRoute.login);

  factory AuthState.loading() =>
      const AuthState(isLoading: true, route: AuthRoute.login);

  factory AuthState.error(String message) => AuthState(
        errorMessage: message,
        isAuthenticated: false,
        route: AuthRoute.login,
      );

  /// Convenience: test a permission without a provider.
  bool can(String permission) => permissions.contains(permission);
}
