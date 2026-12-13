import 'package:flutter/material.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';

/// Branded splash shown while the auth gate initialises (phase 6).
///
/// ONE continuous splash with the native launch screen: flat brand
/// green (`AppColors.primary`) with the same logo at the same size
/// (192dp) and the same screen-centred position as
/// `android/.../launch_background.xml`, so the native -> Flutter
/// handoff at the first frame is invisible. The name and the loading
/// indicator fade in below the logo only once the Flutter frame is
/// live — they are content appearing on the same splash, not a second
/// splash screen.
///
/// It is shown ONLY while the session restore (and the forced-change
/// check) genuinely runs — there is no artificial delay: the gate
/// replaces it with the login screen / shell / tenant picker the
/// moment initialisation settles.
class SplashScreen extends StatelessWidget {
  const SplashScreen({super.key, this.errorMessage, this.onRetry});

  /// PERF-H1: when session restore exceeds its deadline the gate
  /// shows this honest error + retry instead of an endless spinner.
  final String? errorMessage;
  final VoidCallback? onRetry;

  /// Logo size and gap, identical to the native launch drawable
  /// (192dp item, centred). Keep in sync with launch_background.xml.
  static const double _logoSize = 192;
  static const double _logoGap = 24;

  Widget _logo() {
    return Image.asset(
      'assets/images/app_logo.png',
      width: _logoSize,
      height: _logoSize,
      fit: BoxFit.cover,
      semanticLabel: 'مدرسہ 360 لوگو',
      // A missing or unbundled asset must never break the splash:
      // fall back to a branded mark (surface tile with 360 in
      // Nastaleeq) — same pattern as the login screen, inverted for
      // the dark green.
      errorBuilder: (context, error, stackTrace) => Container(
        width: _logoSize,
        height: _logoSize,
        color: AppColors.surface,
        child: Center(
          child: Text(
            '360',
            style: AppTypography.labelNastaliq.copyWith(
              color: AppColors.primary,
              fontSize: 40,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.primary,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final centerY = constraints.maxHeight / 2;
          return Stack(
            children: [
              // Logo, screen-centred at the native size: the first
              // Flutter frame is pixel-identical to the native splash.
              Positioned(
                top: centerY - _logoSize / 2,
                left: 0,
                right: 0,
                child: Center(child: _logo()),
              ),
              // Name + spinner, below the logo. They start transparent
              // and fade in on the same splash once Flutter is live.
              Positioned(
                top: centerY + _logoSize / 2 + _logoGap,
                left: 0,
                right: 0,
                child: TweenAnimationBuilder<double>(
                  tween: Tween<double>(begin: 0, end: 1),
                  duration: const Duration(milliseconds: 400),
                  builder: (context, opacity, child) =>
                      Opacity(opacity: opacity, child: child),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'مدرسہ 360',
                        style: AppTypography.headingLarge.copyWith(
                          color: AppColors.surface,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 24),
                      if (errorMessage == null)
                        const CircularProgressIndicator(
                          color: AppColors.surface,
                        )
                      else ...[
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 32),
                          child: Text(
                            errorMessage!,
                            textAlign: TextAlign.center,
                            style: AppTypography.labelNastaliq.copyWith(
                              color: AppColors.surface,
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        OutlinedButton(
                          onPressed: onRetry,
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppColors.surface,
                            side: const BorderSide(color: AppColors.surface),
                            minimumSize: const Size(160, 48),
                          ),
                          child: Text(
                            'دوبارہ کوشش کریں',
                            style: AppTypography.labelNastaliq.copyWith(
                              color: AppColors.surface,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
