/// صارف انتظام فراہم کنندہ
/// User Management Provider — Riverpod state for roles & user accounts
///
/// SECURITY (P0, 2026-09-25): the client-side SUPABASE_SERVICE_KEY read and
/// the direct Auth Admin REST calls were REMOVED. Privileged Auth operations
/// (create/delete auth users) now go through the `manage-users` Edge
/// Function (server-side, service key never leaves the server). If that
/// function is not deployed yet, the op returns an honest error instead of
/// falling back to a client-held service key.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../core/errors/error_boundary.dart';
import '../core/observability/app_logger.dart';
import '../core/services/supabase_service.dart';
import '../core/utils/network_timeout.dart';
import '../data/models/app_role.dart';
import '../data/models/user_account.dart';

// ─────────────────────────────────────────────────────────────
// State
// ─────────────────────────────────────────────────────────────

class UserManagementState {
  final List<UserAccount> accounts;
  final List<AppRole> roles;
  final bool isLoading;
  final String? error;

  const UserManagementState({
    this.accounts = const [],
    this.roles = const [],
    this.isLoading = false,
    this.error,
  });

  UserManagementState copyWith({
    List<UserAccount>? accounts,
    List<AppRole>? roles,
    bool? isLoading,
    String? error,
    bool clearError = false,
  }) {
    return UserManagementState(
      accounts: accounts ?? this.accounts,
      roles: roles ?? this.roles,
      isLoading: isLoading ?? this.isLoading,
      error: clearError ? null : (error ?? this.error),
    );
  }

  /// Seed with all system roles when the DB table is not yet created.
  static UserManagementState initial() => const UserManagementState(
        roles: AppRole.allSystemRoles,
      );
}

// ─────────────────────────────────────────────────────────────
// Notifier
// ─────────────────────────────────────────────────────────────

class UserManagementNotifier extends StateNotifier<UserManagementState> {
  UserManagementNotifier() : super(UserManagementState.initial());

  final _client = SupabaseService.client;

  // ── Load ──────────────────────────────────────────────────

  Future<void> loadAll() async {
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      await Future.wait([
        _loadAccounts(),
        _loadRoles(),
      ]).withNetworkTimeout();
    } catch (e) {
      AppLogger().warning('UserManagementNotifier.loadAll failed', error: e);
      state = state.copyWith(
        isLoading: false,
        error: 'ڈیٹا لوڈ نہیں ہوا: $e',
      );
      return;
    }
    state = state.copyWith(isLoading: false);
  }

  Future<void> _loadAccounts() async {
    try {
      final rows = await _client.from('user_accounts').select().order('name');
      state = state.copyWith(
        accounts: rows.map((r) => UserAccount.fromJson(r)).toList(),
      );
    } on PostgrestException {
      // table may not exist yet — keep empty list
    }
  }

  Future<void> _loadRoles() async {
    try {
      final rows = await _client
          .from('app_roles')
          .select()
          .order('is_system', ascending: false);
      if (rows.isEmpty) {
        // seed system defaults
        state = state.copyWith(
          roles: AppRole.allSystemRoles,
        );
      } else {
        state = state.copyWith(
          roles: rows.map((r) => AppRole.fromJson(r)).toList(),
        );
      }
    } on PostgrestException {
      // table may not exist yet — stay with all seeded defaults
      if (state.roles.isEmpty) {
        state = state.copyWith(roles: AppRole.allSystemRoles);
      }
    }
  }

  // ── User Account CRUD ─────────────────────────────────────

  /// Maps an Edge Function failure to an honest, actionable message.
  /// A 404 / not-found means the server function is not deployed yet —
  /// surfaced as "requires server function" (never silently degraded).
  /// All other failures go through [ErrorBoundary] so no driver text
  /// reaches displayable state.
  String _serverFunctionError(FunctionException e, StackTrace st) {
    final msg = e.toString().toLowerCase();
    if (msg.contains('404') || msg.contains('not found')) {
      return 'یہ عمل سرور فنکشن درکار رکھتا ہے — manage-users Edge Function '
          'ابھی deploy نہیں ہوا (requires server function)';
    }
    return ErrorBoundary.handleErrorSimple(e, st, tag: 'users/manage');
  }

  /// Creates a real Supabase Auth user via the `manage-users` Edge Function
  /// (server-side; the service key never touches the client), then stores
  /// metadata in user_accounts.
  ///
  /// SEC-H15: the requested role is sent as plain *data* (`role` + the
  /// tenant it applies to) — never inside `app_metadata`, which is
  /// caller-writable and therefore not a trustable role signal. The server
  /// derives authority from `tenant_memberships`, not from metadata.
  ///
  /// Returns null on success, or an error message. If the Edge Function is
  /// not deployed yet, returns a "requires server function" error instead of
  /// attempting any client-side privileged call.
  Future<String?> createAccount(UserAccount account, {String? tenantId}) async {
    if (account.password == null || account.password!.length < 10) {
      return 'پاس ورڈ کم از کم 10 حروف کا ہونا چاہیے';
    }

    state = state.copyWith(isLoading: true, clearError: true);

    // ── Step 1: Create user in Supabase Auth via Edge Function ──────────
    String? authUserId;
    try {
      final res = await _client.functions.invoke(
        'manage-users',
        body: {
          'action': 'create_user',
          'email': account.email,
          'password': account.password,
          'user_metadata': {'name': account.name},
          // Role as data (SEC-H15): the function validates it against the
          // tenant's active role keys and creates the membership. tenant_id
          // and role must travel together per the function's contract.
          if (tenantId != null) 'tenant_id': tenantId,
          if (tenantId != null) 'role': account.roleName,
        },
      );
      final data = res.data;
      if (data is Map) {
        authUserId = (data['id'] ?? data['user_id'])?.toString();
      }
      if (authUserId == null || authUserId.isEmpty) {
        state = state.copyWith(
            isLoading: false, error: 'Server did not return a user id');
        return 'Server did not return a user id';
      }
      AppLogger().info('[UserMgmt] Auth user created via manage-users',
          context: {'auth_user_id': authUserId});
    } on FunctionException catch (e, st) {
      AppLogger()
          .warning('UserManagementNotifier.createAccount failed', error: e);
      final msg = _serverFunctionError(e, st);
      state = state.copyWith(isLoading: false, error: msg);
      return msg;
    } catch (e, st) {
      final msg = ErrorBoundary.handleErrorSimple(e, st, tag: 'users/manage');
      state = state.copyWith(isLoading: false, error: msg);
      return msg;
    }

    // ── Step 2: Store metadata in public.user_accounts ──────────────────
    try {
      final row = account.toJson()..['id'] = authUserId; // use Auth UUID as PK
      final data =
          await _client.from('user_accounts').insert(row).select().single();
      state = state.copyWith(
        accounts: [...state.accounts, UserAccount.fromJson(data)],
        isLoading: false,
      );
    } on PostgrestException catch (e) {
      // Auth user created but DB row failed — still show success with warning
      AppLogger().warning('[UserMgmt] user_accounts insert failed', error: e);
      final optimistic = UserAccount(
        id: authUserId,
        name: account.name,
        email: account.email,
        roleName: account.roleName,
        roleNameUrdu: account.roleNameUrdu,
      );
      state = state.copyWith(
        accounts: [...state.accounts, optimistic],
        isLoading: false,
      );
    } catch (e) {
      AppLogger().warning('[UserMgmt] user_accounts insert error', error: e);
      state = state.copyWith(isLoading: false);
    }

    return null; // success
  }

  Future<String?> updateAccount(UserAccount account) async {
    if (account.id == null) return 'شناخت نہیں ملی';
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      await _client
          .from('user_accounts')
          .update(account.toJson())
          .eq('id', account.id!);
      state = state.copyWith(
        isLoading: false,
        accounts: state.accounts
            .map((a) => a.id == account.id ? account : a)
            .toList(),
      );
      return null;
    } on PostgrestException catch (e, st) {
      final msg = ErrorBoundary.handleErrorSimple(e, st, tag: 'users/manage');
      state = state.copyWith(isLoading: false, error: msg);
      return msg;
    } catch (e) {
      AppLogger()
          .warning('UserManagementNotifier.updateAccount failed', error: e);
      // Optimistic update
      state = state.copyWith(
        isLoading: false,
        accounts: state.accounts
            .map((a) => a.id == account.id ? account : a)
            .toList(),
      );
      return null;
    }
  }

  Future<String?> toggleAccountStatus(UserAccount account) =>
      updateAccount(account.copyWith(isActive: !account.isActive));

  /// Deletes the Auth user via the `manage-users` Edge Function, then
  /// removes the user_accounts row. If the Edge Function is unavailable the
  /// whole op is refused (deleting the DB row while the Auth user survives
  /// would orphan the account).
  Future<String?> deleteAccount(String id) async {
    state = state.copyWith(isLoading: true, clearError: true);

    // ── Delete from Supabase Auth via Edge Function ───────────────────
    try {
      await _client.functions.invoke(
        'manage-users',
        body: {'action': 'delete_user', 'user_id': id},
      );
    } on FunctionException catch (e, st) {
      AppLogger()
          .warning('UserManagementNotifier.deleteAccount failed', error: e);
      final msg = _serverFunctionError(e, st);
      state = state.copyWith(isLoading: false, error: msg);
      return msg;
    } catch (e, st) {
      final msg = ErrorBoundary.handleErrorSimple(e, st, tag: 'users/manage');
      state = state.copyWith(isLoading: false, error: msg);
      return msg;
    }

    // ── Remove from user_accounts table ─────────────────────
    try {
      await _client.from('user_accounts').delete().eq('id', id);
    } on PostgrestException catch (e, st) {
      final msg = ErrorBoundary.handleErrorSimple(e, st, tag: 'users/manage');
      state = state.copyWith(isLoading: false, error: msg);
      return msg;
    } catch (e) {
      AppLogger()
          .warning('UserManagementNotifier.deleteAccount failed', error: e);
      // optimistic remove
    }
    state = state.copyWith(
      isLoading: false,
      accounts: state.accounts.where((a) => a.id != id).toList(),
    );
    return null;
  }

  // ── Role CRUD ─────────────────────────────────────────────

  Future<String?> createRole(AppRole role) async {
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      final data = await _client
          .from('app_roles')
          .insert(role.toJson())
          .select()
          .single();
      final created = AppRole.fromJson(data);
      state = state.copyWith(
        roles: [...state.roles, created],
        isLoading: false,
      );
      return null;
    } on PostgrestException {
      // Optimistic add
      final optimistic = AppRole(
        id: DateTime.now().millisecondsSinceEpoch.toString(),
        name: role.name,
        nameUrdu: role.nameUrdu,
        description: role.description,
        permissions: role.permissions,
      );
      state = state.copyWith(
        roles: [...state.roles, optimistic],
        isLoading: false,
      );
      return null;
    } catch (e) {
      AppLogger().warning('UserManagementNotifier.createRole failed', error: e);
      state = state.copyWith(isLoading: false);
      return null;
    }
  }

  Future<String?> updateRole(AppRole role) async {
    if (role.id == null) return 'شناخت نہیں ملی';
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      await _client.from('app_roles').update(role.toJson()).eq('id', role.id!);
    } on PostgrestException catch (e) {
      AppLogger().warning('UserManagementNotifier.updateRole failed', error: e);
      // optimistic
    } catch (e) {
      AppLogger().warning('UserManagementNotifier.updateRole failed', error: e);
      // optimistic
    }
    state = state.copyWith(
      isLoading: false,
      roles: state.roles.map((r) => r.name == role.name ? role : r).toList(),
    );
    return null;
  }

  Future<String?> deleteRole(AppRole role) async {
    if (role.isSystem) return 'بنیادی کردار حذف نہیں ہو سکتا';
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      await _client.from('app_roles').delete().eq('id', role.id ?? '');
    } catch (e) {
      AppLogger().warning('UserManagementNotifier.deleteRole failed', error: e);
      // optimistic
    }
    state = state.copyWith(
      isLoading: false,
      roles: state.roles.where((r) => r.name != role.name).toList(),
    );
    return null;
  }
}

// ─────────────────────────────────────────────────────────────
// Providers
// ─────────────────────────────────────────────────────────────

final userManagementProvider =
    StateNotifierProvider<UserManagementNotifier, UserManagementState>(
  (_) => UserManagementNotifier(),
);

/// Convenience: just the accounts list.
final userAccountsProvider = Provider<List<UserAccount>>(
  (ref) => ref.watch(userManagementProvider).accounts,
);

/// Convenience: just the roles list.
final appRolesProvider = Provider<List<AppRole>>(
  (ref) => ref.watch(userManagementProvider).roles,
);
