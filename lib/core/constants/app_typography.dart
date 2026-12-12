import 'package:flutter/material.dart';

/// مدرسہ 360 - خطاطی
/// Typography system — binding rule (user, 2026-12-11; supersedes
/// REG-P4-004).
///
/// EVERY text element in the app renders in Nafees Nastaleeq — labels,
/// hints, body, small text, buttons, chips, dropdowns, dialogs,
/// snackbars, tooltips, table cells, empty states, English subtitles,
/// numbers/dates. Nafees is the primary family on every style; there
/// is no second PRIMARY family anywhere in UI code (the old split —
/// Nastaleeq display/nav/labels, Noto Naskh Arabic body/small — is
/// retired).
///
/// One measured exception, and it is a GLYPH fallback, not a second
/// family: Nafees Nastaleeq has NO Latin letters (A–Z, a–z), no em/en
/// dash (—/–) and no & — verified with fontTools on the bundled TTF
/// (2026-12-11, phase 4; cmap 140 glyphs: Urdu + digits + basic
/// punctuation only). English text ("Student ID Card"), roll numbers
/// (D-2026-001) and "—" separators CANNOT render in Nafees — the
/// glyphs do not exist. So every style carries
/// `fontFamilyFallback: [naskhFamily]`: Noto Naskh Arabic (OFL,
/// bundled, cmap 1551 glyphs: full Latin + Urdu) supplies exactly the
/// glyphs Nafees lacks. Urdu and digits render in Nafees; Latin
/// letters render in the embedded Naskh fallback — never the platform
/// system font. Removing the fallback makes Latin text fall back to
/// Roboto on phones (the "font didn't load" complaint) and render as
/// zero-width blanks in tests (proven by stat_card_360_test, phase 4:
/// "Total madrasas" collapsed to one line without it).
///
/// * All styles (headings, titles, body, labels, buttons, hero): Nafees
///   Nastaleeq, fallback Naskh for missing glyphs only. Nastaliq is
///   tall, so body/multi-line styles keep line height ≥ 2.0 and no
///   nuqta ever clips; single-line component labels (chips, buttons,
///   badges, tabs) use [AppTypography.labelCentered] at height 1.7
///   with proportional leading so the ink centres in its container
///   (phase 11). Nastaleeq stays legible at ≥ 15sp.
/// * COLOURS are theme-supplied (phase 7, dark mode): on-surface styles
///   carry NO colour here — [AppTheme] sets the per-slot colour in the
///   light and dark text themes, and direct uses inherit the ambient
///   DefaultTextStyle colour. Only styles that sit on a fixed dark fill
///   (white button/app-bar/hero labels) hardcode white.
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

  /// Noto Naskh Arabic — GLYPH FALLBACK ONLY, never a primary family.
  ///
  /// Supplies the glyphs Nafees Nastaleeq lacks (Latin letters, em/en
  /// dash, & — fontTools-verified on the bundled TTF). No style uses
  /// this as its [TextStyle.fontFamily]; it appears only in
  /// `fontFamilyFallback` lists. The font-audit test
  /// (test/font_audit_test.dart) enforces that.
  static const String naskhFamily = 'NotoNaskhArabic';

  /// Base display style: Nafees Nastaleeq, Naskh glyph fallback.
  static TextStyle get _displayBase => const TextStyle(
        fontFamily: nastaliqFamily,
        fontFamilyFallback: [naskhFamily],
      );

  /// Base hero style: Nafees regular, Naskh glyph fallback.
  ///
  /// Formerly the Jameel Kasheeda subset; Kasheeda went with the font
  /// swap (REG-P3-019), so hero styles now use the regular Nafees
  /// family at the same sizes and line heights.
  static TextStyle get _kasheedaBase => const TextStyle(
        fontFamily: nastaliqFamily,
        fontFamilyFallback: [naskhFamily],
      );

  /// Base body style: Nafees Nastaleeq (binding rule, user 2026-12-11),
  /// Naskh glyph fallback.
  ///
  /// Body, labels and secondary buttons render in Nastaleeq like every
  /// other text in the app. Height stays 2.0 — Nastaleeq needs it so
  /// nuqtas never clip and lines never collide.
  static TextStyle get _bodyBase => const TextStyle(
        fontFamily: nastaliqFamily,
        fontFamilyFallback: [naskhFamily],
        height: 2.0,
      );

  // ------------------------------------------------------------------
  // Display styles — Nafees Nastaleeq, line height ≥ 2.0.
  // ------------------------------------------------------------------

  static TextStyle get headingLarge => _displayBase.copyWith(
        fontSize: 34,
        fontWeight: FontWeight.bold,
        height: 2.0,
      );

  static TextStyle get headingMedium => _displayBase.copyWith(
        fontSize: 28,
        fontWeight: FontWeight.bold,
        height: 2.0,
      );

  static TextStyle get headingSmall => _displayBase.copyWith(
        fontSize: 24,
        fontWeight: FontWeight.w600,
        height: 2.0,
      );

  static TextStyle get titleLarge => _displayBase.copyWith(
        fontSize: 22,
        fontWeight: FontWeight.w600,
        height: 2.0,
      );

  static TextStyle get titleMedium => _displayBase.copyWith(
        fontSize: 19,
        fontWeight: FontWeight.w500,
        height: 2.0,
      );

  static TextStyle get titleSmall => _displayBase.copyWith(
        fontSize: 16,
        fontWeight: FontWeight.w500,
        height: 2.0,
      );

  /// True when [text] contains Urdu/Arabic-script characters.
  ///
  /// Use for bilingual labels whose language is only known from the string
  /// itself: pick [labelNastaliq] for Urdu text; Latin text in a
  /// Nastaleeq style renders through the Naskh glyph fallback (Nafees
  /// has no Latin letters — see the class doc).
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
  // Body / label / button styles — Nafees Nastaleeq, like everything
  // else. Every style below inherits the Nastaleeq _bodyBase, so
  // labels, hints, buttons, subtitles and body text all render in
  // Nafees Nastaleeq.
  // ------------------------------------------------------------------

  static TextStyle get bodyLarge => _bodyBase.copyWith(
        fontSize: 17,
        fontWeight: FontWeight.normal,
      );

  static TextStyle get bodyMedium => _bodyBase.copyWith(
        fontSize: 16,
        fontWeight: FontWeight.normal,
      );

  /// Nastaleeq legibility floor: Urdu text never renders below 15sp
  /// (REG-P3-003). Every small Nastaleeq style sits exactly on the floor
  /// — do not lower these again; shrinking a label means switching the
  /// widget to a non-Urdu (Latin/digit) treatment, never a smaller
  /// Nastaleeq size. Body styles keep the same 15sp sizes.
  static TextStyle get bodySmall => _bodyBase.copyWith(
        fontSize: 15,
        fontWeight: FontWeight.normal,
      );

  static TextStyle get labelLarge => _bodyBase.copyWith(
        fontSize: 16,
        fontWeight: FontWeight.w500,
      );

  static TextStyle get labelMedium => _bodyBase.copyWith(
        fontSize: 15,
        fontWeight: FontWeight.w500,
      );

  static TextStyle get labelSmall => _bodyBase.copyWith(
        fontSize: 15,
        fontWeight: FontWeight.w500,
      );

  /// Optically centred single-line label — chips, buttons, badges,
  /// status pills, tab labels (phase 11).
  ///
  /// Nafees metrics are ascent 0.75em / descent 0.096em, so at the
  /// body line height of 2.0 with even leading distribution the ink
  /// of a short label sits in the upper half of its line box: inside
  /// a bordered chip/button the label looked high with dead space
  /// below it, and a leading icon (centred on the box) sat below the
  /// ink (user screenshots, 2026-12-12). Height 1.7 with
  /// proportional leading distribution moves the baseline down so
  /// the ink centres in the container and aligns with its icon —
  /// measured against h2.0-even / h1.7-even / trimmed variants in
  /// rendered probes.
  ///
  /// Single-line component labels ONLY. Multi-line and body text
  /// keep height 2.0 (Nastaleeq lines collide below ~1.9x); a
  /// two-line label in an open layout uses [labelNastaliq] /
  /// [labelSmall], not this style.
  static TextStyle get labelCentered => _displayBase.copyWith(
        fontSize: 16,
        fontWeight: FontWeight.w500,
        height: 1.7,
        leadingDistribution: TextLeadingDistribution.proportional,
      );

  /// [labelCentered] at the 15sp Nastaleeq floor — badges and
  /// status pills.
  static TextStyle get labelCenteredSmall => _displayBase.copyWith(
        fontSize: 15,
        fontWeight: FontWeight.w500,
        height: 1.7,
        leadingDistribution: TextLeadingDistribution.proportional,
      );

  static TextStyle get buttonText => _bodyBase.copyWith(
        fontSize: 18,
        fontWeight: FontWeight.w600,
        color: Colors.white,
        // Single-line button label: optically centred like
        // [labelCentered] (phase 11), not body line height.
        height: 1.7,
        leadingDistribution: TextLeadingDistribution.proportional,
      );

  /// Primary button label in Nafees Nastaleeq (18sp, semibold, white).
  ///
  /// This is the themed default for filled buttons ([app_theme.dart]
  /// wires it into [elevatedButtonTheme]) so every Urdu primary-button
  /// label in the app renders in Nastaleeq. [buttonText] is the
  /// secondary-button style in the same family.
  static TextStyle get buttonNastaliq => _displayBase.copyWith(
        fontSize: 18,
        fontWeight: FontWeight.w600,
        color: Colors.white,
        height: 1.7,
        leadingDistribution: TextLeadingDistribution.proportional,
      );

  static TextStyle get appBarTitle => _displayBase.copyWith(
        fontSize: 24,
        fontWeight: FontWeight.bold,
        color: Colors.white,
        height: 2.0,
      );

  /// Bottom-nav / rail label — single-line component label, so the
  /// centred metrics of [labelCentered] at the 15sp floor (phase 11).
  static TextStyle get navLabel => _displayBase.copyWith(
        fontSize: 15,
        fontWeight: FontWeight.w500,
        height: 1.7,
        leadingDistribution: TextLeadingDistribution.proportional,
      );

  /// Helper to create a custom display (Nastaleeq) style.
  static TextStyle custom({
    double fontSize = 15,
    FontWeight fontWeight = FontWeight.normal,
    Color? color,
    double height = 2.0,
  }) {
    return _displayBase.copyWith(
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color,
      height: height,
    );
  }

  /// Helper to create a custom body style (Nastaleeq).
  static TextStyle customBody({
    double fontSize = 16,
    FontWeight fontWeight = FontWeight.normal,
    Color? color,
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
