/// مدرسہ 360 — ونڈوز ونڈو کروم
/// Bridges the app's effective brightness to the native Windows title
/// bar (phase 12). The runner paints the title bar from the Windows
/// system theme at startup; when the user picks an in-app theme that
/// differs, this channel (`madrassa360/window`, implemented in
/// windows/runner/flutter_window.cpp) repaints it so a dark app never
/// sits under a white title bar.
///
/// No-op on every non-Windows platform, and failures are swallowed:
/// title-bar colour is cosmetic and must never break startup.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class WindowChrome {
  WindowChrome._();

  static const MethodChannel _channel = MethodChannel('madrassa360/window');

  static bool? _lastDark;

  /// Reports the app's effective brightness to the native window.
  /// Deduped: the channel is only hit when the brightness flips.
  static void syncTitleBarDark(bool dark) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.windows) return;
    if (_lastDark == dark) return;
    _lastDark = dark;
    _channel.invokeMethod<void>('setTitleBarDark', dark).catchError((_) {
      // Runner without the channel (older build): keep the system-theme
      // title bar. Cosmetic only — never surface this.
      return null;
    });
  }

  /// Test-only reset of the dedupe latch.
  @visibleForTesting
  static void resetForTest() => _lastDark = null;
}
