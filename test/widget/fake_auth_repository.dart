/// Shared test fixture: a controllable [AuthRepository] fake for widget tests.
///
/// Implementation files under test that consume it:
///   lib/presentation/screens/auth/login_screen.dart
///   lib/presentation/screens/auth/tenant_picker_screen.dart
///   lib/providers/auth_provider.dart (authRepositoryProvider override)
///
/// `AuthRepository`'s field initializer reads `SupabaseService.client`, so
/// every test file that builds this fake must first call
/// `Supabase.initialize(url: ..., publishableKey: ...)` (no network is touched —
/// the URL is never requested because all sign-in paths go through the
/// overridden methods below).

import 'dart:async';

import 'package:madrasa_360/core/errors/app_exceptions.dart';
import 'package:madrasa_360/data/repositories/auth_repository.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

class FakeAuthRepository extends AuthRepository {
  FakeAuthRepository();

  final _events = StreamController<sb.AuthState>.broadcast();

  /// When set, [signIn] delegates to this handler. Otherwise it throws.
  Future<AppUser> Function(String email, String password)? signInHandler;

  AppUser? sessionUser;

  @override
  Stream<sb.AuthState> get authStateChanges => _events.stream;

  @override
  Future<AppUser> signIn({
    required String email,
    required String password,
  }) async {
    if (signInHandler != null) return signInHandler!(email, password);
    throw const AuthenticationException(userMessageUr: 'لاگ ان میں خرابی');
  }

  /// When set, [checkTenantAccess] delegates to this handler. Otherwise it
  /// returns null (unknown — callers proceed, mirroring offline tolerance).
  Future<TenantAccess?> Function(String tenantId)? checkTenantAccessHandler;

  @override
  Future<TenantAccess?> checkTenantAccess({required String tenantId}) async {
    if (checkTenantAccessHandler != null) {
      return checkTenantAccessHandler!(tenantId);
    }
    return null;
  }

  @override
  Future<AppUser?> getSessionUser() async => sessionUser;

  @override
  Future<void> signOut() async {
    sessionUser = null;
    _events.add(sb.AuthState(sb.AuthChangeEvent.signedOut, null));
  }

  /// When set, [updatePassword] delegates to this handler. Otherwise it
  /// falls through to the base implementation (real Supabase call).
  Future<void> Function(String newPassword)? updatePasswordHandler;

  @override
  Future<void> updatePassword({required String newPassword}) async {
    if (updatePasswordHandler != null) {
      return updatePasswordHandler!(newPassword);
    }
    return super.updatePassword(newPassword: newPassword);
  }

  @override
  Future<void> sendPasswordReset({required String email}) async {}

  void dispose() => _events.close();

  /// Push an error into the auth-state stream, mirroring what gotrue does
  /// when a background token refresh fails (e.g. DNS down at launch):
  /// it calls `notifyException`, which is `Stream.addError` on its
  /// broadcast auth-state stream.
  void emitError(Object error) => _events.addError(error);
}

/// A signed-in teacher user for tests that need [currentUserProvider].
AppUser fakeTeacherUser() => const AppUser(
      id: 'user-teacher-1',
      email: 'teacher@test.local',
      name: 'Test Teacher',
      role: UserRole.teacher,
    );
