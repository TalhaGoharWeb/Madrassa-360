/// Honest replacement for Flutter's release-mode grey error box.
///
/// When a subtree throws during build/layout, the framework swaps it
/// for [ErrorWidget]. In release builds the default is a flat grey
/// rectangle (#C0C0C0) that expands to fill its constraints — owner
/// filmed exactly that on the dashboard («مدرسے کے شعبے» greyed out,
/// 13 Dec 2026): a huge grey block with no explanation. Whatever the
/// underlying throw, the user must never see that. This builder shows
/// a bounded Urdu error card instead: fixed maximum height, plain
/// colours, no theme/MediaQuery/Directionality ancestor required (the
/// broken subtree may sit above all of those), and it cannot throw.
library;

import 'package:flutter/material.dart';

import '../constants/app_colors.dart';
import '../constants/app_typography.dart';

/// Installs the honest error card as [ErrorWidget.builder].
/// Call once at startup, before runApp.
void installHonestErrorWidget() {
  ErrorWidget.builder =
      (FlutterErrorDetails details) => const HonestErrorCard();
}

/// Bounded Urdu error card shown in place of a broken subtree.
class HonestErrorCard extends StatelessWidget {
  const HonestErrorCard({super.key});

  @override
  Widget build(BuildContext context) {
    // Theme-aware (UI-H3): the old fixed light-amber card glared in
    // dark mode. Theme.of falls back to a default theme when no
    // ancestor exists, so this still cannot throw above MaterialApp.
    final theme = Theme.of(context);
    final warning = AppColors.foreground(AppColors.warning, theme.brightness);
    final textColor = theme.colorScheme.onSurface;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Container(
        margin: const EdgeInsets.all(8),
        padding: const EdgeInsets.all(16),
        constraints: const BoxConstraints(maxHeight: 160),
        decoration: BoxDecoration(
          color: warning.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: warning.withValues(alpha: 0.45)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, color: warning, size: 28),
            SizedBox(height: 8),
            Text(
              'یہ حصہ لوڈ نہیں ہو سکا',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: AppTypography.nastaliqFamily,
                fontFamilyFallback: const [AppTypography.naskhFamily],
                fontSize: 16,
                height: 1.7,
                color: textColor,
              ),
            ),
            Text(
              'براہ کرم ایپ دوبارہ کھولیں یا انتظامیہ کو اطلاع دیں',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: AppTypography.nastaliqFamily,
                fontFamilyFallback: const [AppTypography.naskhFamily],
                fontSize: 13,
                height: 1.7,
                color: textColor,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
