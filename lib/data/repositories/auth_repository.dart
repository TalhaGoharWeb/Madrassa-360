/// تصدیق کا ذخیرہ
/// Authentication Repository — wraps Supabase Auth (Phase 3: production-grade)
///
/// Covers Mission §19: email/password sign-in, password reset / account
/// recovery, session persistence & expiry, sign-out, and auth state events.
/// All failures surface as typed [AppException]s — never raw SDK errors.

import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb, visibleForTesting;
import 'package:supabase_flutter/supabase_flutter.dart' as sb;
import '../../core/services/supabase_service.dart';
import '../../core/observability/app_logger.dart';
import '../../core/utils/error_handler.dart';
import '../../core/utils/network_timeout.dart';
import 'network_error.dart';

// ─────────────────────────────────────────────────────────────
// User Role
// ─────────────────────────────────────────────────────────────

enum UserRole {
  // Platform
  superAdmin,
  franchiseManager,
  // Madrasa
  madrasaAdmin,
  admin, // legacy alias for madrasaAdmin
  editor,
  // Academic
  academicManager,
  teacher,
  attendanceOfficer,
  // Finance
  accountant,
  financeManager,
  // Other departments
  libraryManager,
  hostelManager,
  announcementManager,
  admissionOfficer,
  itManager,
  // External
  parent,
  student,
}

// ─────────────────────────────────────────────────────────────
// AppUser — the app's own user model (wraps Supabase user)
// ─────────────────────────────────────────────────────────────

class AppUser {
  final String id;
  final String email;
  final String name;
  final UserRole role;
  final String? phone;
  final String? photoUrl;

  /// Permission codes loaded from Supabase RBAC tables (or offline fallback).
  final Set<String> permissions;

  /// The madrasa this user is primarily associated with (null for platform roles).
  final String? madrasaId;

  const AppUser({
    required this.id,
    required this.email,
    required this.name,
    required this.role,
    this.phone,
    this.photoUrl,
    this.permissions = const {},
    this.madrasaId,
  });

  /// Build from a Supabase [user] + the matching row from public.profiles.
  factory AppUser.fromSupabase(
    sb.User user,
    Map<String, dynamic> profile,
  ) {
    // SEC-H15: never resolve the role from app_metadata — it is
    // caller-writable through manage-users and therefore spoofable. The
    // server-owned `profiles.role` (trigger-locked) is the only source;
    // server permission checks never consult the client's role anyway.
    // Case-insensitive match so 'superAdmin', 'superadmin', 'SUPERADMIN' all work.
    final rawRole = (profile['role'] as String?)?.trim() ?? 'teacher';

    final role = UserRole.values.firstWhere(
      (r) => r.name.toLowerCase() == rawRole.toLowerCase(),
      orElse: () => UserRole.teacher,
    );

    AppLogger().debug('[Auth] resolved role: "$rawRole" → ${role.name}');

    return AppUser(
      id: user.id,
      email: user.email ?? '',
      name: profile['name'] as String? ?? user.email ?? '',
      role: role,
      phone: profile['phone'] as String?,
      photoUrl: profile['photo_url'] as String?,
      // madrasaId is loaded here but permissions are loaded separately
      // via PermissionService after login (see AuthNotifier).
      madrasaId: profile['madrasa_id'] as String?,
    );
  }

  /// Convenience: check a single permission without a provider.
  bool can(String permission) => permissions.contains(permission);

  /// True for platform-wide roles (superAdmin, franchiseManager).
  bool get isPlatformRole =>
      role == UserRole.superAdmin || role == UserRole.franchiseManager;

  /// True for madrasa staff (can access admin panel).
  bool get isStaff => role != UserRole.parent && role != UserRole.student;

  AppUser copyWith({
    String? name,
    String? phone,
    String? photoUrl,
    Set<String>? permissions,
    String? madrasaId,
  }) {
    return AppUser(
      id: id,
      email: email,
      name: name ?? this.name,
      role: role,
      phone: phone ?? this.phone,
      photoUrl: photoUrl ?? this.photoUrl,
      permissions: permissions ?? this.permissions,
      madrasaId: madrasaId ?? this.madrasaId,
    );
  }
}

// ─────────────────────────────────────────────────────────────
// TenantAccess — result of `check_tenant_access(uuid)` (038/049)
// ─────────────────────────────────────────────────────────────

/// The login-time suspension gate's answer for one tenant.
///
/// The RPC returns jsonb `{allowed, reason, suspension_reason,
/// admin_message, expires_at}` (migrations 038, hardened 049: non-members
/// get `allowed:false, reason:'forbidden'` with NULL details). Members of
/// a suspended tenant still see their own details so the app can render
/// the suspended-state screen.
///
/// `reason` values: `ok`, `suspended`, `expired`, `not_found`,
/// `forbidden`.
class TenantAccess {
  final bool allowed;
  final String reason;
  final String? suspensionReason;
  final String? adminMessage;
  final DateTime? expiresAt;

  const TenantAccess({
    required this.allowed,
    required this.reason,
    this.suspensionReason,
    this.adminMessage,
    this.expiresAt,
  });

  /// True only for the definitive "this tenant is suspended" answer.
  bool get isSuspended => !allowed && reason == 'suspended';

  /// True for the definitive "this tenant's term has ended" answer.
  bool get isExpired => !allowed && reason == 'expired';

  factory TenantAccess.fromJson(Map<String, dynamic> json) {
    final expiresRaw = json['expires_at'];
    return TenantAccess(
      allowed: json['allowed'] as bool? ?? false,
      reason: (json['reason'] as String?)?.trim() ?? 'unknown',
      suspensionReason: json['suspension_reason'] as String?,
      adminMessage: json['admin_message'] as String?,
      expiresAt: expiresRaw is String ? DateTime.tryParse(expiresRaw) : null,
    );
  }
}

/// Convert a Supabase auth error message to plain Urdu (REG-P3-059).
///
/// Top-level (and unit-tested) so the mapping is provable without a
/// client; [AuthRepository._mapAuthError] delegates to it.
///
/// Login hardening: "invalid credentials" and "user not found" collapse
/// to ONE generic message — the caller must not learn whether the
/// e-mail exists (account-enumeration resistance).
String mapAuthErrorToUrdu(String message) {
  final lower = message.toLowerCase();
  if (lower.contains('invalid login credentials') ||
      lower.contains('invalid email or password') ||
      lower.contains('user not found') ||
      lower.contains('no user found')) {
    return 'غلط ای میل یا پاس ورڈ';
  }
  if (lower.contains('email not confirmed')) {
    return 'ای میل کی تصدیق نہیں ہوئی';
  }
  if (lower.contains('too many requests') || lower.contains('rate limit')) {
    return 'بہت زیادہ کوششیں — کچھ دیر بعد دوبارہ کوشش کریں';
  }
  if (lower.contains('expired') || lower.contains('invalid refresh')) {
    return 'سیشن ختم ہو گیا — دوبارہ لاگ ان کریں';
  }
  return 'لاگ ان میں خرابی';
}

// ─────────────────────────────────────────────────────────────
// AuthRepository
// ─────────────────────────────────────────────────────────────

/// WIN-H1 — password-reset redirect target, chosen per platform.
///
/// Desktop (Windows/macOS/Linux) and iOS use the custom scheme
/// `io.supabase.madrasa360://login-callback`: the Windows installer
/// registers that protocol in HKLM and the runner forwards the link
/// to the running instance (main.cpp `SendAppLinkToInstance`), and
/// iOS registers it in Info.plist. The old hard-coded https callback
/// opened a browser on Windows and never reached the app, so reset
/// could not complete there. Android keeps the https App Link
/// (manifest intent-filter for madrassa360.com/auth/callback).
///
/// Web returns to the SAME origin the app was served from
/// (`<origin>/auth/callback`, [webOrigin] = Uri.base.origin) so a
/// reset requested on the deployed web app — or a preview/staging
/// origin — lands back in that deployment, not on the production
/// marketing domain. Without a usable http(s) origin it falls back
/// to the production https callback.
///
/// OWNER ACTION: every origin's `/auth/callback` URL (and the
/// custom scheme) must be in the Supabase project's Auth redirect
/// allowlist (Dashboard → Authentication → URL Configuration), or
/// Supabase silently falls back to the Site URL. macOS/Linux do not
/// register the scheme yet — see docs/WINDOWS_BUILD.md (Wave D
/// notes).
@visibleForTesting
String passwordResetRedirectTo({
  required TargetPlatform platform,
  required bool isWeb,
  String? webOrigin,
}) {
  if (isWeb) {
    final origin = webOrigin?.trim() ?? '';
    final parsed = Uri.tryParse(origin);
    if (parsed != null &&
        (parsed.scheme == 'https' || parsed.scheme == 'http') &&
        parsed.host.isNotEmpty) {
      return '$origin/auth/callback';
    }
    return 'https://madrassa360.com/auth/callback';
  }
  if (platform == TargetPlatform.android) {
    return 'https://madrassa360.com/auth/callback';
  }
  return 'io.supabase.madrasa360://login-callback';
}

class AuthRepository {
  final _client = SupabaseService.client;

  // ── Sign In ──────────────────────────────────────────────────

  /// Sign in with [email] + [password]. Returns [AppUser] on success.
  /// Throws [AuthenticationException] / [NetworkException] on failure.
  Future<AppUser> signIn({
    required String email,
    required String password,
  }) async {
    final cleanEmail = email.trim();
    if (cleanEmail.isEmpty || password.isEmpty) {
      throw ValidationException(userMessageUr: 'ای میل اور پاس ورڈ ضروری ہیں');
    }
    try {
      final response = await _client.auth
          .signInWithPassword(
            email: cleanEmail,
            password: password,
          )
          .withNetworkTimeout();

      final user = response.user;
      if (user == null) {
        throw AuthenticationException(userMessageUr: 'لاگ ان ناکام');
      }

      final profile = await _fetchProfile(user.id);
      return AppUser.fromSupabase(user, profile);
    } on TimeoutException catch (e) {
      AppLogger().warning('AuthRepository.signIn timed out', error: e);
      throw NetworkException(
          userMessageUr: 'جواب میں تاخیر ہوئی — براہ کرم دوبارہ کوشش کریں');
    } on sb.AuthException catch (e) {
      AppLogger().warning('AuthRepository.signIn failed', error: e);
      throw AuthenticationException(userMessageUr: _mapAuthError(e.message));
    } on AuthenticationException {
      rethrow;
    } catch (e) {
      // dart:io exception types do not exist on web (a failed fetch
      // is an http ClientException there) — classify by predicate.
      if (isHandshakeError(e)) {
        throw NetworkException(
            userMessageUr: 'نیٹ ورک ہینڈشیک ناکام — برا کرم دوبارہ کوشش کریں');
      }
      if (isTlsHandshakeError(e)) {
        throw NetworkException(
            userMessageUr: 'SSL/TLS خرابی — سیکیورٹی کنکشن ناکام');
      }
      if (isSocketOfflineError(e)) {
        throw NetworkException(
            userMessageUr: 'انٹرنیٹ کنکشن نہیں — برا کرم نیٹ ورک چیک کریں');
      }
      // Phase 7: ErrorHandler.logError now routes to AppLogger (file log +
      // redaction); the duplicate debugPrint is removed to avoid double logging.
      ErrorHandler.logError(e, null);
      throw AuthenticationException(userMessageUr: 'لاگ ان میں خرابی');
    }
  }

  // ── Sign Out ─────────────────────────────────────────────────

  /// Sign out locally and revoke the server session.
  Future<void> signOut() async {
    try {
      await _client.auth.signOut().timeout(const Duration(seconds: 8));
    } on sb.AuthException catch (e) {
      AppLogger().warning('AuthRepository.signOut failed', error: e);
      throw AuthenticationException(userMessageUr: _mapAuthError(e.message));
    } catch (e) {
      ErrorHandler.logError(e, null);
      // Local session is cleared by the SDK even when the server call fails;
      // don't block logout on a network error.
      AppLogger().warning('[Auth] signOut error (non-fatal)', error: e);
    }
  }

  // ── Password Reset / Account Recovery ────────────────────────

  /// Send a password-reset email via Supabase Auth.
  /// The recovery link redirects per platform ([passwordResetRedirectTo]:
  /// custom scheme on desktop/iOS, https App Link on Android); the SDK's
  /// deep-link observer turns it into a PASSWORD_RECOVERY session, which
  /// the auth provider routes to the set-new-password screen (SEC-H13).
  /// Throws [ValidationException] for a blank email, [AuthenticationException]
  /// for rate-limits, [NetworkException] when offline.
  ///
  /// NOTE: the message is deliberately identical whether or not the account
  /// exists — no account-enumeration oracle (login hardening).
  Future<void> sendPasswordReset({required String email}) async {
    final cleanEmail = email.trim();
    if (cleanEmail.isEmpty) {
      throw ValidationException(userMessageUr: 'ای میل ضروری ہے');
    }
    try {
      await _client.auth
          .resetPasswordForEmail(
            cleanEmail,
            redirectTo: passwordResetRedirectTo(
              platform: defaultTargetPlatform,
              isWeb: kIsWeb,
              // Origin-based return on web (see passwordResetRedirectTo);
              // Uri.base.origin is only meaningful in a browser.
              webOrigin: kIsWeb ? Uri.base.origin : null,
            ),
          )
          .withNetworkTimeout();
    } on sb.AuthException catch (e) {
      AppLogger().warning('AuthRepository.sendPasswordReset failed', error: e);
      throw AuthenticationException(userMessageUr: _mapAuthError(e.message));
    } catch (e) {
      if (isSocketOfflineError(e)) {
        throw NetworkException(
            userMessageUr: 'انٹرنیٹ کنکشن نہیں — برا کرم نیٹ ورک چیک کریں');
      }
      // Phase 7: ErrorHandler.logError now routes to AppLogger (file log +
      // redaction); the duplicate debugPrint is removed to avoid double logging.
      ErrorHandler.logError(e, null);
      throw AuthenticationException(
          userMessageUr: 'پاس ورڈ ری سیٹ لنک بھیجنے میں خرابی');
    }
  }

  /// Set a new password for the current recovery session (SEC-H13).
  /// Throws [ValidationException] for weak/mismatched input (validated by
  /// the caller too), [AuthenticationException] on failure.
  Future<void> updatePassword({required String newPassword}) async {
    if (newPassword.length < 10) {
      throw ValidationException(
          userMessageUr: 'پاس ورڈ کم از کم 10 حروف کا ہونا چاہیے');
    }
    try {
      await _client.auth.updateUser(
        sb.UserAttributes(password: newPassword),
      );
    } on sb.AuthException catch (e) {
      AppLogger().warning('AuthRepository.updatePassword failed', error: e);
      throw AuthenticationException(userMessageUr: _mapAuthError(e.message));
    } catch (e) {
      ErrorHandler.logError(e, null);
      throw AuthenticationException(
          userMessageUr: 'پاس ورڈ تبدیل کرنے میں خرابی');
    }
  }

  // ── Session ──────────────────────────────────────────────────

  /// The persisted Supabase session (restored automatically at app start),
  /// or null when signed out / expired.
  sb.Session? get currentSession => _client.auth.currentSession;

  /// The currently signed-in Supabase user, or null.
  sb.User? get currentUser => _client.auth.currentUser;

  /// True when a session exists (SDK auto-refreshes tokens in the background).
  bool get isSignedIn => _client.auth.currentSession != null;

  /// Force a token refresh. Throws [AuthenticationException] when the
  /// refresh token is expired/revoked — callers should then sign out.
  ///
  /// REG-P3-030 (ACCEPTED — device revocation is advisory-only):
  /// setting `device_sessions.revoked_at` (migration 018) does NOT
  /// invalidate an already-issued Supabase JWT, and this refresh does NOT
  /// consult `device_sessions` — a revoked device keeps working until its
  /// access token expires and the refresh token is rejected server-side
  /// (which only happens when the admin also revokes the session via
  /// `auth.signOut()` / the Auth admin API). A real fix needs short-lived
  /// access tokens + refresh rotation with a server-side revocation check
  /// on refresh (migration 018 documents the options: a Supabase Auth
  /// Hook rejecting token issuance/refresh for revoked devices, or an Edge
  /// Function `check-session` invoked by the app on login/heartbeat).
  /// That is architectural work for a later wave — do NOT build a
  /// half-working client-side revocation check here: it would give a
  /// false sense of enforcement while the JWT still works.
  Future<void> refreshSession() async {
    try {
      await _client.auth.refreshSession();
    } on sb.AuthException catch (e) {
      AppLogger().warning('AuthRepository.refreshSession failed', error: e);
      throw AuthenticationException(userMessageUr: _mapAuthError(e.message));
    } catch (e) {
      ErrorHandler.logError(e, null);
      throw AuthenticationException(
          userMessageUr: 'سیشن ریفریش ناکام — دوبارہ لاگ ان کریں');
    }
  }

  /// Returns the current [AppUser] from an existing session, or null.
  Future<AppUser?> getSessionUser() async {
    final user = _client.auth.currentUser;
    if (user == null) return null;
    try {
      final profile = await _fetchProfile(user.id);
      return AppUser.fromSupabase(user, profile);
    } catch (e) {
      AppLogger().warning('AuthRepository.getSessionUser failed', error: e);
      return null;
    }
  }

  // ── Tenant access gate (REG-P2-016) ──────────────────────────

  /// Calls `check_tenant_access(p_tenant_id)` (038/049) for the login-time
  /// suspension gate: the app must show a suspended-state screen instead
  /// of entering a suspended/expired tenant.
  ///
  /// Returns null when the check itself cannot be performed (offline, RLS
  /// denial, unexpected payload) — callers keep the session in that case
  /// (offline tolerance, same tri-state convention as the account-active
  /// check in [AuthNotifier]); only a definitive `allowed:false` blocks
  /// entry. RLS still enforces suspension server-side for every query.
  Future<TenantAccess?> checkTenantAccess({required String tenantId}) async {
    try {
      final response = await _client.rpc(
        'check_tenant_access',
        params: {'p_tenant_id': tenantId},
      ).timeout(const Duration(seconds: 8));
      final map = _asJsonMap(response);
      if (map == null) return null;
      return TenantAccess.fromJson(map);
    } catch (e) {
      ErrorHandler.logError(e, null);
      return null;
    }
  }

  /// Coerce an RPC payload to a string-keyed map. PostgREST decodes a
  /// jsonb return value as a [Map]; a String payload is decoded
  /// defensively. Anything else is not a usable answer (null).
  static Map<String, dynamic>? _asJsonMap(dynamic response) {
    if (response is Map<String, dynamic>) return response;
    if (response is Map) {
      return response.map((k, v) => MapEntry(k.toString(), v));
    }
    if (response is String) {
      try {
        final decoded = jsonDecode(response);
        if (decoded is Map<String, dynamic>) return decoded;
        if (decoded is Map) {
          return decoded.map((k, v) => MapEntry(k.toString(), v));
        }
      } catch (e) {
        AppLogger().warning(
            'AuthRepository._asJsonMap: JSON decode failed, using fallback',
            error: e);
        return null;
      }
    }
    return null;
  }

  // ── Auth State Stream ────────────────────────────────────────

  /// Emits Supabase [AuthState] events.
  /// Relevant events: SIGNED_IN, SIGNED_OUT, TOKEN_REFRESHED, USER_UPDATED.
  /// A failed background refresh surfaces as SIGNED_OUT (session expired).
  Stream<sb.AuthState> get authStateChanges => _client.auth.onAuthStateChange;

  // ── Helpers ──────────────────────────────────────────────────

  /// Fetch a single row from public.profiles by [userId].
  Future<Map<String, dynamic>> _fetchProfile(String userId) async {
    try {
      final row = await _client
          .from('profiles')
          .select()
          .eq('id', userId)
          .maybeSingle()
          .timeout(const Duration(seconds: 8));
      // Profile may not exist yet (e.g. trigger hasn't run) — empty map.
      return row ?? {};
    } on TimeoutException catch (e) {
      // PERF-H1: a stalled profile read must not strand the splash
      // or sign the user out — the session user alone is enough to
      // proceed (name falls back until the profile loads elsewhere).
      AppLogger().warning('AuthRepository._fetchProfile timed out', error: e);
      return {};
    }
  }

  /// Convert Supabase error messages to Urdu (delegates to the
  /// top-level [mapAuthErrorToUrdu], REG-P3-059).
  String _mapAuthError(String message) => mapAuthErrorToUrdu(message);
}
