/// ایپ کا مقامی ورژن
/// Local app version reader.
///
/// Single source of truth: `version.json` at the repo root (the same file
/// the release workflows read; declared as a bundled asset in pubspec.yaml).
/// Falls back to [kFallbackAppVersion] when the asset cannot be read
/// (e.g. unit tests without a Flutter binding) — never throws.

import 'dart:convert';

import 'package:flutter/services.dart';
import '../observability/app_logger.dart';

/// Must stay in sync with pubspec `version:` and root `version.json`
/// (guarded by tool/check_versions.py). Includes the +build number:
/// compareSemver treats a higher build of the same version as newer
/// (Wave G NEW-H2), so the fallback must carry it too.
const String kFallbackAppVersion = '1.0.0+1';

/// Reads the app's own version string including build (e.g. "1.0.0+1").
/// Never throws.
Future<String> readLocalAppVersion() async {
  try {
    final raw = await rootBundle.loadString('version.json');
    final map = jsonDecode(raw) as Map<String, dynamic>;
    final v = (map['version'] as String?)?.trim();
    if (v != null && v.isNotEmpty) {
      // Carry the build number so a same-version/higher-build release
      // is recognised as an update (Wave G NEW-H2).
      final b = map['build'];
      final build = b is int ? b : int.tryParse('${b ?? ''}');
      return (build != null && !v.contains('+')) ? '$v+$build' : v;
    }
  } catch (e) {
    AppLogger().warning(
        'readLocalAppVersion: JSON decode failed, using fallback',
        error: e);
    // Offline-safe / test-safe: fall through to the compiled-in fallback.
  }
  return kFallbackAppVersion;
}
