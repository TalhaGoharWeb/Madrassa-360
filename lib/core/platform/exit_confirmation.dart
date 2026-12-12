/// مدرسہ 360 — ایپ بند کرنے کی تصدیق
/// Single coordinator for the "ایپ بند کریں؟" confirmation, shared by
/// every exit path so they can never stack dialogs or fight each other:
///
/// * Android system back at a shell root (PopScope in AppShell /
///   MasterAdminShell, phase 5),
/// * Windows window close — X button / Alt+F4 — which reaches Dart as
///   [AppLifecycleListener.onExitRequested] (phase 12; before this, the
///   PC version closed instantly with no confirmation),
/// * the confirm action itself, which calls `SystemNavigator.pop()`;
///   on desktop that posts a window close, which re-enters
///   [handleExitRequest] — the [_confirmed] latch makes that second
///   pass return "exit" immediately instead of asking again.
///
/// State is static because the exit paths live in different subtrees
/// (two shells + the app-level lifecycle listener) but describe one
/// process-wide decision.
library;

import 'dart:ui' show AppExitResponse;

import 'package:flutter/widgets.dart';

import '../design/m360_dialog.dart';

class ExitConfirmation {
  ExitConfirmation._();

  static bool _dialogOpen = false;
  static bool _confirmed = false;

  /// Context that opened the current dialog, used to detect a latch
  /// left behind by a torn-down tree (its showDialog future never
  /// completes, so [_dialogOpen] would otherwise stick forever).
  static BuildContext? _dialogContext;

  /// True once the user has confirmed exit in this process. Exposed for
  /// tests; production code should go through [confirm] /
  /// [handleExitRequest].
  static bool get confirmed => _confirmed;

  /// Shows the confirmation dialog (unless already confirmed or already
  /// asking). Completes true only when the user confirms; confirming
  /// latches [confirmed] so the subsequent platform exit request is
  /// honoured without a second dialog.
  static Future<bool> confirm(BuildContext context) async {
    if (_confirmed) return true;
    if (_dialogOpen) {
      // A dialog is already asking — unless the tree that opened it is
      // gone (teardown without dismissal), in which case the latch is
      // stale and this request must be allowed to ask again.
      if (_dialogContext != null && _dialogContext!.mounted) return false;
      _dialogOpen = false;
      _dialogContext = null;
    }
    _dialogOpen = true;
    _dialogContext = context;
    try {
      final ok = await showM360ConfirmDialog(
        context,
        title: 'ایپ بند کریں؟',
        message: 'کیا آپ واقعی ایپ بند کرنا چاہتے ہیں؟',
        confirmLabel: 'ہاں، بند کریں',
        cancelLabel: 'منسوخ کریں',
      );
      if (ok) _confirmed = true;
      return ok;
    } finally {
      _dialogOpen = false;
      _dialogContext = null;
    }
  }

  /// [AppLifecycleListener.onExitRequested] handler. [context] is the
  /// root navigator's context; when it is unavailable (navigator not
  /// mounted yet) the exit is allowed — never trap the user in an app
  /// that cannot ask.
  static Future<AppExitResponse> handleExitRequest(
      BuildContext? context) async {
    if (_confirmed) return AppExitResponse.exit;
    if (context == null || !context.mounted) return AppExitResponse.exit;
    final ok = await confirm(context);
    return ok ? AppExitResponse.exit : AppExitResponse.cancel;
  }

  /// Test-only reset of the process-wide latch.
  @visibleForTesting
  static void resetForTest() {
    _dialogOpen = false;
    _confirmed = false;
    _dialogContext = null;
  }
}
