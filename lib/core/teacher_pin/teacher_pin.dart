/// استاد PIN — مشترکہ فون پر شناخت
/// Teacher PIN (Phase 15c, Tier-3 item 24 — Sijil shared-phone model).
///
/// SECURITY POSTURE — read before touching:
/// * The device stays logged in as the madrasa account. Server auth
///   and RLS are bound to THAT account; a PIN changes nothing
///   server-side. PIN verification is device-local ATTRIBUTION
///   (whose name the register carries), never a security boundary,
///   and the UI says so plainly.
/// * PINs are stored DEVICE-LOCAL ONLY, salted SHA-256, never on
///   the server: staff SELECT is row-level (007), so a pin_hash
///   column would be readable by every staff.view holder and would
///   ride the sync envelope to every device — a 4-digit hash
///   exposed that way falls to offline brute force instantly.
///   Consequence (stated in UI): PINs are set per device; a new
///   phone needs PINs set again. The tenant on/off switch IS
///   server-side (tenant_settings.teacher_pin_enabled, 077).
/// * Attempts are rate-limited on device: 5 wrong tries lock that
///   ustaz's PIN for 5 minutes (persisted, survives restart).
library;

import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Who the register should be attributed to after PIN verification.
class TeacherAttribution {
  final String staffId;
  final String staffName;

  /// Linked auth user id, when the staff row has one. Stamped into
  /// marked_by / recorded_by / teacher_id so existing name
  /// resolution (who-didn't-mark) shows the ustaz. Null when the
  /// staff row is unlinked — the logged-in account stays the stamp
  /// and only the device UI shows the ustaz name (honest limit).
  final String? userId;

  const TeacherAttribution({
    required this.staffId,
    required this.staffName,
    this.userId,
  });
}

bool isValidPin(String pin) => RegExp(r'^\d{4}$').hasMatch(pin);

String hashPin(String pin, String salt) =>
    sha256.convert(utf8.encode('$salt:$pin')).toString();

String newSalt() {
  final rng = Random.secure();
  return List.generate(16, (_) => rng.nextInt(256))
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
}

enum PinVerifyResult { ok, wrong, locked, notSet }

/// Device-local PIN store (SharedPreferences). Keys are scoped by
/// tenant + staff so switching madrasa never mixes PINs.
class TeacherPinStore {
  TeacherPinStore({SharedPreferences? prefs, DateTime Function()? now})
      : _prefsOverride = prefs,
        _now = now ?? DateTime.now;

  final SharedPreferences? _prefsOverride;
  final DateTime Function() _now;

  static const maxAttempts = 5;
  static const lockoutDuration = Duration(minutes: 5);

  Future<SharedPreferences> get _prefs async =>
      _prefsOverride ?? await SharedPreferences.getInstance();

  String _key(String tenantId, String staffId) =>
      'teacher_pin:$tenantId:$staffId';
  String _attemptsKey(String tenantId, String staffId) =>
      'teacher_pin_attempts:$tenantId:$staffId';
  String _lockKey(String tenantId, String staffId) =>
      'teacher_pin_lock:$tenantId:$staffId';
  String _enabledKey(String tenantId) => 'teacher_pin_enabled:$tenantId';

  Future<bool> hasPin(String tenantId, String staffId) async =>
      (await _prefs).containsKey(_key(tenantId, staffId));

  Future<void> setPin(String tenantId, String staffId, String pin) async {
    if (!isValidPin(pin)) {
      throw ArgumentError('PIN چار ہندسوں کا ہونا چاہیے');
    }
    final prefs = await _prefs;
    final salt = newSalt();
    await prefs.setString(_key(tenantId, staffId),
        jsonEncode({'salt': salt, 'hash': hashPin(pin, salt)}));
    await prefs.remove(_attemptsKey(tenantId, staffId));
    await prefs.remove(_lockKey(tenantId, staffId));
  }

  Future<void> removePin(String tenantId, String staffId) async {
    final prefs = await _prefs;
    await prefs.remove(_key(tenantId, staffId));
    await prefs.remove(_attemptsKey(tenantId, staffId));
    await prefs.remove(_lockKey(tenantId, staffId));
  }

  /// Remaining lockout, or null when not locked.
  Future<Duration?> lockRemaining(String tenantId, String staffId) async {
    final prefs = await _prefs;
    final untilMs = prefs.getInt(_lockKey(tenantId, staffId));
    if (untilMs == null) return null;
    final remaining =
        DateTime.fromMillisecondsSinceEpoch(untilMs).difference(_now());
    return remaining.isNegative ? null : remaining;
  }

  Future<PinVerifyResult> verify(
      String tenantId, String staffId, String pin) async {
    final prefs = await _prefs;
    final raw = prefs.getString(_key(tenantId, staffId));
    if (raw == null) return PinVerifyResult.notSet;
    if (await lockRemaining(tenantId, staffId) != null) {
      return PinVerifyResult.locked;
    }
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    final expected = decoded['hash'] as String;
    final actual = hashPin(pin, decoded['salt'] as String);
    if (_constantTimeEquals(actual, expected)) {
      await prefs.remove(_attemptsKey(tenantId, staffId));
      return PinVerifyResult.ok;
    }
    final attempts = (prefs.getInt(_attemptsKey(tenantId, staffId)) ?? 0) + 1;
    if (attempts >= maxAttempts) {
      await prefs.setInt(
        _lockKey(tenantId, staffId),
        _now().add(lockoutDuration).millisecondsSinceEpoch,
      );
      await prefs.remove(_attemptsKey(tenantId, staffId));
      return PinVerifyResult.locked;
    }
    await prefs.setInt(_attemptsKey(tenantId, staffId), attempts);
    return PinVerifyResult.wrong;
  }

  bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  /// Cached tenant switch (server is source of truth; cache lets
  /// the gate work offline on the shared phone).
  Future<bool> enabledCached(String tenantId) async =>
      (await _prefs).getBool(_enabledKey(tenantId)) ?? false;

  Future<void> setEnabledCached(String tenantId, bool enabled) async =>
      (await _prefs).setBool(_enabledKey(tenantId), enabled);
}
