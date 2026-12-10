/// سپابیس کی خدمت
/// Supabase Initialization & Client Accessor
///
/// ─────────────────────────────────────────────
/// DEVELOPER: to change Supabase credentials for a new madrassa,
/// edit  assets/.env  (copy from assets/.env.example).
/// Required keys: SUPABASE_URL and SUPABASE_ANON_KEY
/// ─────────────────────────────────────────────
///
/// SEC-H11: the auth session (access + refresh tokens) is persisted through
/// [SecureAuthStorage] (flutter_secure_storage — Keychain / EncryptedShared
/// Preferences / Credential Vault), never plaintext SharedPreferences.
/// A one-time migration copies any legacy plaintext session into secure
/// storage on first launch after the upgrade.

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../security/secure_auth_storage.dart';

class SupabaseService {
  SupabaseService._(); // private constructor — static-only class

  static bool _initialized = false;

  /// The secure session store in use. Exposed for tests and for the
  /// logout wipe (which must not delete the session — the SDK owns that).
  static SecureAuthStorage? _authStorage;
  static SecureAuthStorage? get authStorage => _authStorage;

  /// Global Supabase client. Use everywhere in the app.
  static SupabaseClient get client => Supabase.instance.client;

  /// Builds the auth options for [Supabase.initialize], factored out so
  /// unit tests can assert the secure adapters are wired without
  /// initializing the SDK (which needs platform channels).
  static FlutterAuthClientOptions buildAuthOptions(String supabaseUrl) {
    final persistSessionKey =
        'sb-${Uri.parse(supabaseUrl).host.split('.').first}-auth-token';
    _authStorage = SecureAuthStorage(persistSessionKey: persistSessionKey);
    return FlutterAuthClientOptions(
      localStorage: _authStorage,
      pkceAsyncStorage: SecureGotrueAsyncStorage(),
      // The SDK's own deep-link observer turns recovery links
      // (https://madrassa360.com/auth/callback via App Links) into
      // PASSWORD_RECOVERY events — required for the forgot-password flow.
      detectSessionInUri: true,
    );
  }

  /// Call once from main() before runApp().
  /// Idempotent — safe to call again on soft restart (see CrashScreen).
  static Future<void> init() async {
    if (_initialized) return;
    // Load .env from assets
    await dotenv.load(fileName: 'assets/.env');

    final url = dotenv.env['SUPABASE_URL'];
    // REG-P3-018: never force-unwrap env config — a missing .env entry
    // used to crash with "Null check operator used on a null value".
    // Throw a descriptive error instead: main() catches bootstrap
    // failures and shows CrashScreen with this message, so the operator
    // sees which key is missing and how to fix it.
    if (url == null || url.isEmpty) {
      throw StateError(
        'Missing SUPABASE_URL in assets/.env — add the Supabase project '
        'URL and rebuild. The app cannot start without it.',
      );
    }
    final publishableKey = dotenv.env['SUPABASE_ANON_KEY'];
    if (publishableKey == null || publishableKey.isEmpty) {
      throw StateError(
        'Missing SUPABASE_ANON_KEY in assets/.env — add the Supabase '
        'publishable key and rebuild. The app cannot start without it.',
      );
    }
    await Supabase.initialize(
      url: url,
      // REG-P3-040: `anonKey` is deprecated in supabase_flutter 2.18 —
      // the same publishable (anon) key is passed as `publishableKey`.
      // The .env variable name (SUPABASE_ANON_KEY) is unchanged so
      // existing deployments keep working.
      publishableKey: publishableKey,
      authOptions: buildAuthOptions(url),
    );
    // Move any pre-SEC-H11 plaintext session into secure storage (best
    // effort — never blocks startup).
    await _authStorage?.migrateFromLegacy();
    _initialized = true;
  }

  /// Convenience: current logged-in Supabase user (nullable).
  static User? get currentUser => client.auth.currentUser;

  /// Convenience: true when a session exists.
  static bool get isSignedIn => currentUser != null;
}
