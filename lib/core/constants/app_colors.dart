import 'dart:math' as math;

import 'package:flutter/material.dart';

/// مدرسہ 360 - رنگوں کی فہرست
/// Madrasa 360 Color Palette — 60/30/10 harmony (PRD v1.0.0).
///
/// Contrast notes (WCAG 2.x, measured — see
/// test/unit/wave4_ui_honesty_contrast_test.dart):
/// * [accentDark] `#B45309` — white text 5.02:1 (AA ≥ 4.5:1).
/// * [error] / [absent] / [pastDue] `#C62828` — white text 5.62:1.
/// * [textSecondary] `#616161` — 5.83:1 on [background], 6.19:1 on white.
/// * [gold] `#C9A227` is the brand accent for logos/borders only: it fails
///   contrast as an icon on BOTH light (2.42:1 on white) and dark
///   (2.63:1 on teal) backgrounds, so icons on dark/teal use [goldLight]
///   `#F5D76E` (4.49:1 on teal, 3.25:1 on the white-15%-over-teal header
///   tile). Darkening gold would fix white backgrounds but drop teal
///   contrast to ~1.3:1 — the wrong direction for the actual usages.
class AppColors {
  AppColors._();

  // Primary — Deep Institutional Teal (30%)
  static const Color primary = Color(0xFF0F6B63);
  static const Color primaryDark = Color(0xFF094742);
  static const Color primaryLight = Color(0xFF4DB6AC);

  // CTA Accent — Warm Action Orange (10%)
  static const Color accent = Color(0xFFF28C28);

  /// CTA orange for filled buttons with white text — 5.02:1 (AA).
  /// The previous `#D97706` measured 3.19:1, below AA for normal text.
  static const Color accentDark = Color(0xFFB45309);

  // Gold — brand accent (logo, highlights)
  static const Color gold = Color(0xFFC9A227);

  /// Light gold for icons / indicator bars on dark or teal backgrounds
  /// (nav rail, profile header tiles). ≥ 3:1 non-text contrast on teal.
  static const Color goldLight = Color(0xFFF5D76E);

  // Attendance Status Colors
  static const Color present = Color(0xFF4CAF50); // حاضر - Green

  /// Red for absent / error states — white text 5.62:1 (AA).
  /// The previous `#F44336` measured 3.68:1, below AA for normal text.
  static const Color absent = Color(0xFFC62828); // غیر حاضر - Red
  static const Color leave = Color(0xFFFFC107); // چھٹی - Amber/Yellow
  static const Color late = Color(0xFF2196F3); // تاخیر سے حاضر - Blue

  // Neutral Colors — Soft Institutional Mint (60%)
  static const Color background = Color(0xFFF1FAF7);
  static const Color surface = Color(0xFFFFFFFF); // White Surface
  static const Color textPrimary = Color(0xFF212121); // Dark Text

  /// Secondary text — 5.83:1 on [background], 6.19:1 on white (AA).
  /// The previous `#757575` measured 4.33:1 on mint, below AA.
  static const Color textSecondary = Color(0xFF616161); // Gray Text
  static const Color divider = Color(0xFFBDBDBD); // Divider Gray

  // ─────────────────────────────────────────────────────────────
  // Dark theme neutrals (phase 7) — dark green-charcoal surfaces in
  // the brand family, so dark mode reads as the same app, not a
  // different one. All pairs measured AA (≥ 4.5:1) — see
  // test/unit/dark_theme_contrast_test.dart:
  // * darkTextPrimary #EAF2F0 — 13.12:1 on darkSurface, 15.03:1 on
  //   darkBackground.
  // * darkTextSecondary #A9BCB7 — 7.51:1 on darkSurface, 8.60:1 on
  //   darkBackground.
  // * primaryLight #4DB6AC (primary-coloured text/icons on dark) —
  //   6.12:1 on darkSurface. NEVER use [primary] as text on dark
  //   (~2.3:1); it stays a fill colour (white on it is 6.36:1).
  // * goldLight #F5D76E — 10.54:1 on darkSurface (gold accents).
  static const Color darkBackground = Color(0xFF0C1F1C);
  static const Color darkSurface = Color(0xFF152B27);
  static const Color darkTextPrimary = Color(0xFFEAF2F0);
  static const Color darkTextSecondary = Color(0xFFA9BCB7);
  static const Color darkDivider = Color(0xFF2C423D);

  // Grey scale — solid greys for text, borders and muted surfaces
  // (REG-P3-005). Material grey values; grey400 == [divider], grey700 ==
  // [textSecondary], grey900 == [textPrimary] — the semantic aliases
  // stay the canonical names, the scale exists so call sites stop
  // reaching for `Colors.grey[N]` / `Colors.black54` literals.
  // Contrast on white: grey600 4.60:1 (AA), grey700 5.92:1 (AA),
  // grey800 9.44:1, grey900 16.10:1. grey500 (3.76:1) and lighter are
  // NOT text-safe — borders, dividers and disabled fills only.
  static const Color grey50 = Color(0xFFFAFAFA);
  static const Color grey100 = Color(0xFFF5F5F5);
  static const Color grey200 = Color(0xFFEEEEEE);
  static const Color grey300 = Color(0xFFE0E0E0);
  static const Color grey400 = Color(0xFFBDBDBD);
  static const Color grey500 = Color(0xFF9E9E9E);
  static const Color grey600 = Color(0xFF757575);
  static const Color grey700 = Color(0xFF616161);
  static const Color grey800 = Color(0xFF424242);
  static const Color grey900 = Color(0xFF212121);

  /// Translucent black scrim for busy overlays (REG-P3-002: the
  /// logo-upload spinner veil). Replaces the `Color(0x52000000)`
  /// literal — do not reintroduce hex scrim literals.
  static const Color scrim = Color(0x52000000);

  // Status Colors
  static const Color success = Color(0xFF4CAF50);
  static const Color warning = Color(0xFFFF9800);

  /// Error red for filled danger buttons with white text — 5.62:1 (AA).
  /// The previous `#F44336` measured 3.68:1, below AA for normal text.
  static const Color error = Color(0xFFC62828);
  static const Color info = Color(0xFF2196F3);

  // Fee Status Colors
  static const Color paid = Color(0xFF4CAF50); // ادا شدہ
  static const Color pending = Color(0xFFFF9800); // زیر التواء
  static const Color pastDue = Color(0xFFC62828); // واجب الادا

  // ─────────────────────────────────────────────────────────────
  // WCAG 2.x contrast helpers (REG-P2-004)
  // ─────────────────────────────────────────────────────────────

  /// WCAG 2.x relative luminance of [color] (0.0 black → 1.0 white).
  static double _relativeLuminance(Color color) {
    double channel(double c) {
      return c <= 0.03928
          ? c / 12.92
          : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
    }

    final r = channel(color.r);
    final g = channel(color.g);
    final b = channel(color.b);
    return 0.2126 * r + 0.7152 * g + 0.0722 * b;
  }

  /// WCAG 2.x contrast ratio between [foreground] and [background]
  /// (1.0 → 21.0). AA needs ≥ 4.5:1 for normal text, ≥ 3:1 for large
  /// text and non-text (icons, indicator bars).
  static double contrastRatio(Color foreground, Color background) {
    final l1 = _relativeLuminance(foreground);
    final l2 = _relativeLuminance(background);
    final lighter = math.max(l1, l2);
    final darker = math.min(l1, l2);
    return (lighter + 0.05) / (darker + 0.05);
  }

  /// Black or white — whichever reads better on [background].
  ///
  /// Used when a tenant brand colour is applied as a fill (app bar,
  /// buttons, FAB): the foreground is chosen by luminance instead of
  /// assuming white text works. For mid-luminance colours neither
  /// choice reaches 4.5:1 — this returns the better of the two.
  static Color onColorFor(Color background) {
    const black = Color(0xFF000000);
    const white = Color(0xFFFFFFFF);
    return contrastRatio(black, background) >= contrastRatio(white, background)
        ? black
        : white;
  }
}
