import 'package:flutter/material.dart';
import 'app_colors.dart';

/// مدرسہ 360 - خطاطی
/// Typography system — resolved policy (REG-P4-004, 2026-12-11).
///
/// Standing rule: Nafees Nastaleeq for display/nav/labels, Noto Naskh
/// Arabic for body and small text. The v4 "Nastaleeq everywhere" policy
/// was drift; this file now states the standing rule again.
///
/// * Display (headings, titles, app-bar title, nav labels, short Urdu
///   labels, primary button labels, hero greetings): Nafees Nastaleeq.
///   Nastaliq is tall, so every Nastaleeq style keeps line height ≥ 2.0
///   and no nuqta ever clips. Nastaleeq stays legible at ≥ 15sp.
/// * Body / labels / secondary buttons (bodyLarge/bodyMedium/bodySmall,
///   labelLarge/labelMedium/labelSmall, buttonText, customBody): Noto
///   Naskh Arabic, sizes unchanged (15–17sp). Naskh does not need the
///   tall line height, but _bodyBase keeps height 2.0 so existing
///   layouts do not shift with the font change.
/// * Hero (main greeting header): Nafees regular. The Jameel Kasheeda
///   subset was removed with the font swap (REG-P3-019) — Kasheeda is
///   Jameel-licensed too, so there is no kasheedaFamily any more;
///   greetingKasheeda/heroKasheeda keep their names so hero call sites
///   don't churn, but they render in the regular Nafees family.
class AppTypography {
  AppTypography._();

  /// Nafees Nastaleeq — display headings.
  ///
  /// The constant keeps its old name so call sites don't churn; the
  /// VALUE changed from 'JameelNooriNastaleeq' to 'NafeesNastaleeq'
  /// (REG-P3-019, 2026-12-11).
  static const String nastaliqFamily = 'NafeesNastaleeq';

  /// Noto Naskh Arabic — body and small text.
  static const String naskhFamily = 'NotoNaskhArabic';

  /// Base display style: Nafees Nastaleeq.
  ///
  /// Defensive fallback to the embedded Naskh family: if the Nastaliq file
  /// ever lacks a glyph (Latin letters, digits), text still renders in an
  /// embedded Urdu font — never the platform system font.
  static TextStyle get _displayBase => const TextStyle(
        fontFamily: nastaliqFamily,
        fontFamilyFallback: [naskhFamily],
      );

  /// Base hero style: Nafees regular (falls back to Naskh).
  ///
  /// Formerly the Jameel Kasheeda subset; Kasheeda went with the font
  /// swap (REG-P3-019), so hero styles now use the regular Nafees
  /// family at the same sizes and line heights.
  static TextStyle get _kasheedaBase => const TextStyle(
        fontFamily: nastaliqFamily,
        fontFamilyFallback: [naskhFamily],
      );

  /// Base body style: Noto Naskh Arabic.
  ///
  /// Body, labels and secondary buttons render in Naskh per the
  /// standing policy (REG-P4-004). The Nastaleeq family stays as a
  /// defensive fallback for glyphs the Naskh file may lack. Height
  /// stays 2.0 — Naskh does not strictly need it, but keeping it means
  /// the font change does not shift any existing layout.
  static TextStyle get _bodyBase => const TextStyle(
        fontFamily: naskhFamily,
        fontFamilyFallback: [nastaliqFamily],
        height: 2.0,
      );

  // ------------------------------------------------------------------
  // Display styles — Nafees Nastaleeq, line height ≥ 2.0.
  // ------------------------------------------------------------------

  static TextStyle get headingLarge => _displayBase.copyWith(
        fontSize: 34,
        fontWeight: FontWeight.bold,
        color: AppColors.textPrimary,
        height: 2.0,
      );

  static TextStyle get headingMedium => _displayBase.copyWith(
        fontSize: 28,
        fontWeight: FontWeight.bold,
        color: AppColors.textPrimary,
        height: 2.0,
      );

  static TextStyle get headingSmall => _displayBase.copyWith(
        fontSize: 24,
        fontWeight: FontWeight.w600,
        color: AppColors.textPrimary,
        height: 2.0,
      );

  static TextStyle get titleLarge => _displayBase.copyWith(
        fontSize: 22,
        fontWeight: FontWeight.w600,
        color: AppColors.textPrimary,
        height: 2.0,
      );

  static TextStyle get titleMedium => _displayBase.copyWith(
        fontSize: 19,
        fontWeight: FontWeight.w500,
        color: AppColors.textPrimary,
        height: 2.0,
      );

  static TextStyle get titleSmall => _displayBase.copyWith(
        fontSize: 16,
        fontWeight: FontWeight.w500,
        color: AppColors.textPrimary,
        height: 2.0,
      );

  /// True when [text] contains Urdu/Arabic-script characters.
  ///
  /// Use for bilingual labels whose language is only known from the string
  /// itself: pick [labelNastaliq] for Urdu text; Latin text in a Nastaleeq
  /// style falls back gracefully through the embedded font chain.
  static bool isUrduText(String text) => RegExp(
        r'[\u0600-\u06FF\u0750-\u077F\u08A0-\u08FF\uFB50-\uFDFF\uFE70-\uFEFF]',
      ).hasMatch(text);

  /// Small Nastaleeq label — stat-card labels, quick-action / section tile
  /// labels, chips, short status lines, tab labels.
  ///
  /// Nastaleeq stays legible at >= 15sp; every use keeps line height >= 2.0
  /// so nuqtas never clip. This is the style that guarantees short Urdu UI
  /// text always renders in the embedded Nafees Nastaleeq family.
  static TextStyle get labelNastaliq => _displayBase.copyWith(
        fontSize: 16,
        fontWeight: FontWeight.w500,
        color: AppColors.textPrimary,
        height: 2.0,
      );

  // ------------------------------------------------------------------
  // Hero styles — Nafees regular for greeting headers only.
  // ------------------------------------------------------------------

  /// Main greeting line (e.g. 'السلام علیکم ورحمۃ اللہ').
  static TextStyle get greetingKasheeda => _kasheedaBase.copyWith(
        fontSize: 26,
        fontWeight: FontWeight.normal,
        color: Colors.white,
        height: 2.2,
      );

  /// Hero user/title line under the greeting.
  static TextStyle get heroKasheeda => _kasheedaBase.copyWith(
        fontSize: 30,
        fontWeight: FontWeight.normal,
        color: Colors.white,
        height: 2.2,
      );

  // ------------------------------------------------------------------
  // Body / label / button styles — Noto Naskh Arabic.
  // Every style below inherits the Naskh _bodyBase, so labels, hints,
  // buttons, subtitles and body text all render in Naskh.
  // ------------------------------------------------------------------

  static TextStyle get bodyLarge => _bodyBase.copyWith(
        fontSize: 17,
        fontWeight: FontWeight.normal,
        color: AppColors.textPrimary,
      );

  static TextStyle get bodyMedium => _bodyBase.copyWith(
        fontSize: 16,
        fontWeight: FontWeight.normal,
        color: AppColors.textPrimary,
      );

  /// Nastaleeq legibility floor: Urdu text never renders below 15sp
  /// (REG-P3-003). Every small Nastaleeq style sits exactly on the floor
  /// — do not lower these again; shrinking a label means switching the
  /// widget to a non-Urdu (Latin/digit) treatment, never a smaller
  /// Nastaleeq size. Naskh body styles keep the same 15sp sizes.
  static TextStyle get bodySmall => _bodyBase.copyWith(
        fontSize: 15,
        fontWeight: FontWeight.normal,
        color: AppColors.textSecondary,
      );

  static TextStyle get labelLarge => _bodyBase.copyWith(
        fontSize: 16,
        fontWeight: FontWeight.w500,
        color: AppColors.textPrimary,
      );

  static TextStyle get labelMedium => _bodyBase.copyWith(
        fontSize: 15,
        fontWeight: FontWeight.w500,
        color: AppColors.textSecondary,
      );

  static TextStyle get labelSmall => _bodyBase.copyWith(
        fontSize: 15,
        fontWeight: FontWeight.w500,
        color: AppColors.textSecondary,
      );

  static TextStyle get buttonText => _bodyBase.copyWith(
        fontSize: 18,
        fontWeight: FontWeight.w600,
        color: Colors.white,
      );

  /// Primary button label in Nafees Nastaleeq (18sp, semibold, white).
  ///
  /// This is the themed default for filled buttons ([app_theme.dart]
  /// wires it into [elevatedButtonTheme]) so every Urdu primary-button
  /// label in the app renders in Nastaleeq. [buttonText] is the Naskh
  /// secondary-button style — the two are intentionally different
  /// families under the resolved policy.
  static TextStyle get buttonNastaliq => _displayBase.copyWith(
        fontSize: 18,
        fontWeight: FontWeight.w600,
        color: Colors.white,
        height: 2.0,
      );

  static TextStyle get appBarTitle => _displayBase.copyWith(
        fontSize: 24,
        fontWeight: FontWeight.bold,
        color: Colors.white,
        height: 2.0,
      );

  static TextStyle get navLabel => _displayBase.copyWith(
        fontSize: 15,
        fontWeight: FontWeight.w500,
        height: 2.0,
      );

  /// Helper to create a custom display (Nastaleeq) style.
  static TextStyle custom({
    double fontSize = 15,
    FontWeight fontWeight = FontWeight.normal,
    Color color = AppColors.textPrimary,
    double height = 2.0,
  }) {
    return _displayBase.copyWith(
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color,
      height: height,
    );
  }

  /// Helper to create a custom body style (Naskh).
  static TextStyle customBody({
    double fontSize = 16,
    FontWeight fontWeight = FontWeight.normal,
    Color color = AppColors.textPrimary,
    double height = 2.0,
  }) {
    return _bodyBase.copyWith(
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color,
      height: height,
    );
  }
}
