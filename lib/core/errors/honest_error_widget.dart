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
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Container(
        margin: const EdgeInsets.all(8),
        padding: const EdgeInsets.all(16),
        constraints: const BoxConstraints(maxHeight: 160),
        decoration: BoxDecoration(
          color: const Color(0xFFFFF8E1),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFFF0C36D)),
        ),
        child: const Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, color: Color(0xFFB7791F), size: 28),
            SizedBox(height: 8),
            Text(
              'یہ حصہ لوڈ نہیں ہو سکا',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: AppTypography.nastaliqFamily,
                fontFamilyFallback: [AppTypography.naskhFamily],
                fontSize: 16,
                height: 1.7,
                color: Color(0xFF5D4037),
              ),
            ),
            Text(
              'براہ کرم ایپ دوبارہ کھولیں یا انتظامیہ کو اطلاع دیں',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: AppTypography.nastaliqFamily,
                fontFamilyFallback: [AppTypography.naskhFamily],
                fontSize: 13,
                height: 1.7,
                color: Color(0xFF5D4037),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
