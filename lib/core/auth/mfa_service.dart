/// دوہری تصدیق (2FA) — Phase 15e, Supabase TOTP.
///
/// The Flutter SDK (gotrue) supports the full TOTP lifecycle:
/// enroll → challengeAndVerify → listFactors → unenroll, plus
/// getAuthenticatorAssuranceLevel() for the login gate. This
/// service is the seam the UI talks to (tests inject a fake).
///
/// Lockout honesty: Supabase TOTP has no recovery codes. If the
/// authenticator is lost, only a platform admin (Supabase
/// dashboard / manage-users) can remove the factor. The UI states
/// this before enrollment — never enroll a user silently.
library;

import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/supabase_service.dart';

class MfaFactorInfo {
  final String id;
  final String? friendlyName;
  final bool verified;
  const MfaFactorInfo(
      {required this.id, this.friendlyName, required this.verified});
}

class MfaEnrollment {
  final String factorId;

  /// otpauth:// URI for authenticator apps (rendered as QR).
  final String uri;

  /// Manual-entry secret.
  final String secret;
  const MfaEnrollment(
      {required this.factorId, required this.uri, required this.secret});
}

abstract class MfaService {
  Future<List<MfaFactorInfo>> listFactors();
  Future<MfaEnrollment> enroll();
  Future<void> verify(String factorId, String code);
  Future<void> unenroll(String factorId);

  /// True when the session is aal1 but a verified factor exists —
  /// the login gate must challenge before entering the shell.
  bool needsChallenge();
}

class SupabaseMfaService implements MfaService {
  GoTrueClient get _auth => SupabaseService.client.auth;

  @override
  Future<List<MfaFactorInfo>> listFactors() async {
    final res = await _auth.mfa.listFactors();
    return [
      for (final f in res.totp)
        MfaFactorInfo(
          id: f.id,
          friendlyName: f.friendlyName,
          verified: f.status == FactorStatus.verified,
        ),
    ];
  }

  @override
  Future<MfaEnrollment> enroll() async {
    final res = await _auth.mfa.enroll(
      factorType: FactorType.totp,
      issuer: 'Madrassa360',
      friendlyName: 'Madrassa360',
    );
    final totp = res.totp;
    if (totp == null) {
      throw StateError('TOTP enrollment returned no secret');
    }
    return MfaEnrollment(factorId: res.id, uri: totp.uri, secret: totp.secret);
  }

  @override
  Future<void> verify(String factorId, String code) async {
    await _auth.mfa.challengeAndVerify(factorId: factorId, code: code);
  }

  @override
  Future<void> unenroll(String factorId) => _auth.mfa.unenroll(factorId);

  @override
  bool needsChallenge() {
    try {
      final aal = _auth.mfa.getAuthenticatorAssuranceLevel();
      return aal.currentLevel == AuthenticatorAssuranceLevels.aal1 &&
          aal.nextLevel == AuthenticatorAssuranceLevels.aal2;
    } catch (_) {
      // Never strand the user on a gate we cannot evaluate.
      return false;
    }
  }
}
