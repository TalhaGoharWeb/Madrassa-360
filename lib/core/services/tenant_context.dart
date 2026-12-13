/// Tenant context — multi-tenant session state (Phase 2 SaaS transformation).
///
/// Holds the *active* tenant for the signed-in user and exposes
/// [currentTenantIdProvider], which every data provider must use to scope
/// its Supabase queries. RLS enforces isolation server-side; this is the
/// client-side companion that always sends the active `tenant_id`.
///
/// Wiring (Phase 3 — done in AuthNotifier):
///   await ref.read(activeTenantIdProvider.notifier).init();  // after sign-in
///   await ref.read(activeTenantIdProvider.notifier).clear(); // after sign-out

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../providers/auth_provider.dart';
import 'supabase_service.dart';
import '../../core/utils/paged_query.dart';

// ─────────────────────────────────────────────
// Model
// ─────────────────────────────────────────────

/// One row of `tenant_memberships` joined with its `tenants` row.
class TenantMembership {
  final String tenantId;
  final String role;
  final String tenantName;
  final String? tenantNameUrdu;
  final String? logoUrl;
  final bool isActive;

  const TenantMembership({
    required this.tenantId,
    required this.role,
    required this.tenantName,
    this.tenantNameUrdu,
    this.logoUrl,
    this.isActive = true,
  });

  factory TenantMembership.fromJson(Map<String, dynamic> json) {
    final tenant = json['tenants'] as Map<String, dynamic>? ?? {};
    return TenantMembership(
      tenantId: (json['tenant_id'] ?? '') as String,
      role: (json['role'] ?? '') as String,
      tenantName: (tenant['name'] ?? '') as String,
      tenantNameUrdu: tenant['name_urdu'] as String?,
      logoUrl: tenant['logo_url'] as String?,
      isActive: json['is_active'] as bool? ?? true,
    );
  }
}

// ─────────────────────────────────────────────
// Memberships of the signed-in user
// ─────────────────────────────────────────────

/// All active tenant memberships for the current user.
/// Returns [] (not an error) when logged out, so watchers never crash.
///
/// The uid is read from the live Supabase session — NOT from
/// [currentUserProvider]. During `AuthNotifier._handleSignedIn` the Riverpod
/// auth state still carries no user (it is only set after the route is
/// decided), so sourcing the uid from the provider returned [] here and that
/// empty list was cached: every tenant user was routed to NoAccessScreen
/// even with a valid, active membership row. The Supabase session is already
/// established whenever this provider is read post-sign-in, so it is the
/// correct source of truth.
///
/// Do NOT re-add a `ref.watch(currentUserProvider)` rebuild trigger here:
/// it closes a dependency cycle — this provider → currentUserProvider →
/// authProvider — and `AuthNotifier._handleSignedIn` invalidates this
/// provider from inside `authProvider`, which Riverpod's debug
/// `_debugAssertCanDependOn` rejects with CircularDependencyError (the
/// tenant-wiring catch swallowed it, memberships stayed [], and the route
/// landed on noAccess). Refreshes are explicit instead: sign-in
/// (`_handleSignedIn`), sign-out (`_handleSignedOut`) and
/// [TenantContext.refresh] all invalidate this provider.
final tenantMembershipsProvider =
    FutureProvider<List<TenantMembership>>((_) async {
  final userId = SupabaseService.client.auth.currentUser?.id;
  if (userId == null) return <TenantMembership>[];
  final rows = await fetchAllPages(
    (from, to) => SupabaseService.client
        .from('tenant_memberships')
        .select(
            'tenant_id, role, is_active, tenants!inner(name, name_urdu, logo_url)')
        .eq('user_id', userId)
        .eq('is_active', true)
        .order('id')
        .range(from, to),
    (r) => r,
  );
  return (rows as List)
      .map((r) => TenantMembership.fromJson(r as Map<String, dynamic>))
      .toList();
});

// ─────────────────────────────────────────────
// Active tenant (persisted)
// ─────────────────────────────────────────────

/// Holds the active tenant id, persisted in SharedPreferences under
/// `active_tenant_id`. Falls back to the first membership once loaded.
class TenantContext extends StateNotifier<String?> {
  TenantContext(this._ref) : super(null);

  final Ref _ref;
  static const prefsKey = 'active_tenant_id';

  /// Restore the saved tenant, or fall back to the first membership.
  /// Call once after login / at app bootstrap.
  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(prefsKey);
    final memberships = await _ref.read(tenantMembershipsProvider.future);
    if (memberships.isEmpty) {
      state = null;
      return;
    }
    final valid = saved != null && memberships.any((m) => m.tenantId == saved);
    final id = valid ? saved : memberships.first.tenantId;
    state = id;
    await prefs.setString(prefsKey, id);
  }

  /// Switch the active tenant, persist the choice, and reload the
  /// effective permission set for the new tenant.
  ///
  /// SEC-M24: the target is validated against the user's server-derived
  /// membership list — an unknown/revoked tenant id is refused instead of
  /// silently adopted (previously any UUID was accepted).
  ///
  /// Throws [StateError] when [id] is not one of the user's active
  /// memberships.
  Future<void> switchTenant(String id) async {
    final memberships = await _ref.read(tenantMembershipsProvider.future);
    final valid = memberships.any((m) => m.tenantId == id && m.isActive);
    if (!valid) {
      throw StateError('اس ادارے تک رسائی نہیں — براہ کرم دوبارہ لاگ ان کریں');
    }
    state = id;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(prefsKey, id);
    // The reload needs the auth subsystem: in the running app authProvider
    // is always alive (AuthGate watches it), but in unit tests the
    // AuthNotifier cannot be constructed without Supabase — and with no
    // signed-in user there is nothing to reload for anyway.
    if (_ref.exists(authProvider)) {
      await _ref.read(authProvider.notifier).refreshPermissions();
    }
  }

  /// Re-fetch memberships and re-resolve the active tenant
  /// (e.g. after login, logout, or role change).
  Future<void> refresh() async {
    _ref.invalidate(tenantMembershipsProvider);
    await init();
  }

  /// Clear the active tenant and drop the persisted choice (on logout).
  Future<void> clear() async {
    state = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(prefsKey);
  }
}

/// The active tenant id (null until [TenantContext.init] runs, or logged out).
final activeTenantIdProvider =
    StateNotifierProvider<TenantContext, String?>((ref) => TenantContext(ref));

// ─────────────────────────────────────────────
// Effective tenant for queries
// ─────────────────────────────────────────────

/// The tenant id every data provider must scope its queries with.
/// Null when logged out or while memberships are still loading —
/// callers must bail out (return []) instead of querying unscoped.
final currentTenantIdProvider = Provider<String?>((ref) {
  final activeId = ref.watch(activeTenantIdProvider);
  final memberships = ref.watch(tenantMembershipsProvider).valueOrNull;
  if (memberships == null || memberships.isEmpty) return null;
  if (activeId != null && memberships.any((m) => m.tenantId == activeId)) {
    return activeId;
  }
  // init() hasn't run yet (or the saved tenant was revoked): first membership.
  return memberships.first.tenantId;
});
