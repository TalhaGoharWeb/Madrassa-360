import 'dart:async';

import 'package:flutter/material.dart';

import 'package:madrasa_360/core/constants/app_colors.dart';
import 'package:madrasa_360/core/constants/app_typography.dart';
import 'design_tokens.dart';

/// مدرسہ 360 — فیڈبیک
/// Central user feedback. Every snackbar in the app goes through
/// [showM360SnackBar]; [M360Toast] covers lightweight overlay toasts.
///
/// Styling is fixed by the design system (never per-screen): floating
/// snackbar, radius 12, teal-dark success / red error, white Nastaleeq text.
/// Duration scales with message length (deep audit UI-Low: a flat 3-4s
/// is not enough to read a long Urdu sentence in Nastaleeq) and the
/// content is a semantics live region so TalkBack announces it.

/// Shows the single canonical snackbar.
///
/// [isError] renders the error style and a longer duration. The [message]
/// must be human-readable Urdu — never a raw exception or error code.
/// Reading-time duration for a feedback message: a 3s (success) /
/// 4s (error) floor, plus ~90ms per character beyond 24 chars, capped
/// at 10s so a long Urdu explanation stays readable without lingering.
Duration m360FeedbackDuration(String message, {bool isError = false}) {
  final base = isError ? 4000 : 3000;
  final extra = (message.runes.length - 24).clamp(0, 70) * 90;
  return Duration(milliseconds: (base + extra).clamp(base, 10000));
}

void showM360SnackBar(
  BuildContext context,
  String message, {
  bool isError = false,
  Duration? duration,
}) {
  final messenger = ScaffoldMessenger.of(context);
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Semantics(
          liveRegion: true,
          child: Text(
            message,
            textDirection: TextDirection.rtl,
            style: AppTypography.bodyMedium.copyWith(color: AppColors.surface),
          ),
        ),
        backgroundColor: isError ? AppColors.error : AppColors.primaryDark,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(M360Radius.md),
          // Phase 10: in dark mode the primaryDark pill is 1.62:1
          // against the background and blended in; a hairline edge
          // keeps the pill distinct. Light mode unchanged.
          side: Theme.of(context).brightness == Brightness.dark
              ? const BorderSide(color: AppColors.darkOutline)
              : BorderSide.none,
        ),
        margin: const EdgeInsets.all(M360Spacing.md),
        duration: duration ?? m360FeedbackDuration(message, isError: isError),
        action: isError
            ? SnackBarAction(
                label: 'ٹھیک ہے',
                textColor: AppColors.surface,
                onPressed: () => messenger.hideCurrentSnackBar(),
              )
            : null,
      ),
    );
}

/// Lightweight overlay toast for non-critical confirmations
/// («محفوظ ہو گیا»). Auto-dismisses; does not block interaction.
class M360Toast {
  M360Toast._();

  /// Shows a toast; safe to call without awaiting.
  static void show(
    BuildContext context,
    String message, {
    bool isError = false,
  }) {
    final overlay = Overlay.of(context);
    final entry = OverlayEntry(
      builder: (context) => _ToastView(
        message: message,
        isError: isError,
      ),
    );
    overlay.insert(entry);
    Timer(m360FeedbackDuration(message, isError: isError), () {
      if (entry.mounted) entry.remove();
    });
  }
}

class _ToastView extends StatelessWidget {
  const _ToastView({required this.message, required this.isError});

  final String message;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      bottom: M360Spacing.xl,
      left: M360Spacing.lg,
      right: M360Spacing.lg,
      child: IgnorePointer(
        child: Material(
          color: Colors.transparent,
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: M360Spacing.md,
                vertical: M360Spacing.sm,
              ),
              decoration: BoxDecoration(
                // Fixed dark pill in both modes (like a snackbar): the
                // white label stays readable. onSurface would turn the
                // pill light in dark mode and hide the white text.
                // NOTE: do not "migrate" this to onSurface.
                color: isError ? AppColors.error : AppColors.textPrimary,
                borderRadius: BorderRadius.circular(M360Radius.pill),
              ),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  message,
                  textDirection: TextDirection.rtl,
                  textAlign: TextAlign.center,
                  style: AppTypography.bodyMedium
                      .copyWith(color: AppColors.surface),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
