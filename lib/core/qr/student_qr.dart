/// طالب علم QR کوڈ — Phase 15e QR attendance.
///
/// Payload format: `M360QR1|<tenantId>|<studentId>|<check8>` where
/// check8 is the first 8 hex chars of SHA-256 over the prefix.
///
/// HONEST SECURITY NOTE: the checksum is NOT a signature. There is
/// no tenant secret on the device to HMAC with (any key shipped in
/// the app or synced to devices would be extractable), so anyone
/// who knows the format can forge a payload. The checksum only
/// rejects random/foreign QR codes and typos. Real authority stays
/// where it always was: the marking account's session + server RLS
/// on the attendance register. A forged card can at most mark a
/// student present in a register the signed-in ustaz already
/// controls — the same thing tapping the roster does.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

class StudentQrPayload {
  final String tenantId;
  final String studentId;
  const StudentQrPayload({required this.tenantId, required this.studentId});
}

class StudentQr {
  StudentQr._();

  static const prefix = 'M360QR1';

  static String _check(String tenantId, String studentId) => sha256
      .convert(utf8.encode('$prefix|$tenantId|$studentId'))
      .toString()
      .substring(0, 8);

  static String encode(String tenantId, String studentId) =>
      '$prefix|$tenantId|$studentId|${_check(tenantId, studentId)}';

  /// Parses [raw]; returns null for anything that is not a
  /// well-formed Madrassa360 student QR (foreign QR, truncated
  /// scan, bad checksum). Never throws.
  static StudentQrPayload? tryParse(String raw) {
    final parts = raw.trim().split('|');
    if (parts.length != 4 || parts[0] != prefix) return null;
    final tenantId = parts[1].trim();
    final studentId = parts[2].trim();
    if (tenantId.isEmpty || studentId.isEmpty) return null;
    if (parts[3].trim().toLowerCase() != _check(tenantId, studentId)) {
      return null;
    }
    return StudentQrPayload(tenantId: tenantId, studentId: studentId);
  }
}
