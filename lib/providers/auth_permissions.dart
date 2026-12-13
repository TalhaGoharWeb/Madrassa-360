part of 'auth_provider.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from auth_provider.dart; behaviour unchanged.

extension AuthNotifierPermissions on AuthNotifier {
  /// The membership display name for [tenantId], or null when unknown.
  String? _tenantNameFor(List<TenantMembership> memberships, String tenantId) {
    for (final m in memberships) {
      if (m.tenantId == tenantId) return m.tenantName;
    }
    return null;
  }

  /// REG-P2-016: `check_tenant_access` for [tenantId] via the repository.
  /// Returns null when the check itself fails (offline/RLS) so callers can
  /// keep the session (offline tolerance) — only a definitive answer gates.
  Future<TenantAccess?> _checkTenantAccess(String tenantId) async {
    try {
      return await _repo.checkTenantAccess(tenantId: tenantId);
    } catch (e, st) {
      ErrorBoundary.handleErrorSimple(e, st, tag: 'auth/tenant-access-check');
      return null;
    }
  }

  /// Loads the effective permission set for [tenantId] via
  /// [AuthorizationService] (server RPC → offline cache → static fallback).
  /// Returns an empty set when no tenant is active.
  Future<Set<String>> _loadPermissionsForActiveTenant({
    required String? tenantId,
    required List<TenantMembership> memberships,
    required bool isPlatformAdmin,
  }) async {
    if (tenantId == null) return <String>{};
    final roleKey = _roleKeyForTenant(
      memberships: memberships,
      tenantId: tenantId,
      isPlatformAdmin: isPlatformAdmin,
    );
    return _ref
        .read(authorizationServiceProvider)
        .ensureLoaded(tenantId, roleKey: roleKey);
  }

  /// The `tenant_memberships.role` key for [tenantId]. Used ONLY to pick the
  /// static offline fallback — it is never sent to the server as authority.
  String _roleKeyForTenant({
    required List<TenantMembership> memberships,
    required String tenantId,
    required bool isPlatformAdmin,
  }) {
    for (final m in memberships) {
      if (m.tenantId == tenantId && m.isActive) return m.role;
    }
    // Platform admins may operate without a membership row.
    if (isPlatformAdmin) return 'platform_owner';
    return '';
  }

  /// True when the user has a row in `platform_admins` or `super_admins`.
  /// Any failure (incl. RLS denial) is treated as "not a platform admin".
  Future<bool> _checkPlatformAdmin(String userId) async {
    return (await _checkPlatformAdminTriState(userId)) ?? false;
  }

  /// Tri-state platform-admin check: true/false on a definitive answer,
  /// null when the check itself failed (network/RLS) so callers can keep
  /// the previous value instead of demoting offline users (SEC-L34).
  Future<bool?> _checkPlatformAdminTriState(String userId) async {
    try {
      // PERF-H1: both checks in parallel with timeouts — previously
      // sequential with none, on the splash critical path.
      // Super admins (public.super_admins, migration 023) are platform
      // admins even without a platform_admins row.
      final rows = await Future.wait([
        SupabaseService.client
            .from('platform_admins')
            .select('role')
            .eq('user_id', userId)
            .maybeSingle()
            .timeout(const Duration(seconds: 8)),
        SupabaseService.client
            .from('super_admins')
            .select('user_id')
            .eq('user_id', userId)
            .maybeSingle()
            .timeout(const Duration(seconds: 8)),
      ]);
      return rows[0] != null || rows[1] != null;
    } catch (e, st) {
      ErrorBoundary.handleErrorSimple(e, st, tag: 'auth/platform-admin-check');
      return null;
    }
  }

  /// SEC-M26: is this account still active? Reads `user_accounts.is_active`
  /// (the row the `set_active` Edge Function action maintains). Returns
  /// null when the check cannot be performed (offline/RLS) — callers keep
  /// the session in that case; only a definitive `false` signs out.
  Future<bool?> _checkAccountActive(String userId) async {
    try {
      final row = await SupabaseService.client
          .from('user_accounts')
          .select('is_active')
          .eq('id', userId)
          .maybeSingle()
          .timeout(const Duration(seconds: 8));
      if (row == null) return null; // no row yet — not our call to judge
      return (row['is_active'] as bool?) ?? true;
    } catch (e, st) {
      ErrorBoundary.handleErrorSimple(e, st, tag: 'auth/account-active-check');
      return null;
    }
  }
}
