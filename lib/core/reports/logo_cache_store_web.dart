/// Web tenant-logo cache: base64 in SharedPreferences (localStorage),
/// keyed per tenant.
///
/// Deliberately NOT a stored database or Cache Storage entry: the
/// sign-out wipe already sweeps SharedPreferences (allowlist only),
/// so the previous tenant's logo cannot survive sign-out. Logos are
/// capped at 5 MB by SafeDownload; a write that exceeds the
/// localStorage quota throws and callers fall back to the neutral
/// emblem — never a broken image, never another tenant's identity.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:shared_preferences/shared_preferences.dart';

String _key(String tenantId) => 'tenant_logo_cache:$tenantId';

/// The tenant-scoped logo cache key (web counterpart of the native
/// cache file path).
Future<String> tenantLogoCachePath(String tenantId) async => _key(tenantId);

Future<Uint8List?> readTenantLogoCache(String tenantId) async {
  final prefs = await SharedPreferences.getInstance();
  final encoded = prefs.getString(_key(tenantId));
  if (encoded == null || encoded.isEmpty) return null;
  try {
    return base64Decode(encoded);
  } on FormatException {
    return null; // corrupt entry: emblem fallback
  }
}

Future<void> writeTenantLogoCache(String tenantId, List<int> bytes) async {
  final prefs = await SharedPreferences.getInstance();
  final ok = await prefs.setString(_key(tenantId), base64Encode(bytes));
  if (!ok) {
    throw StateError('tenant logo cache write refused (storage quota?)');
  }
}

Future<void> clearTenantLogoCache(String tenantId) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.remove(_key(tenantId));
}
