import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../constants/app_colors.dart';
import '../constants/app_typography.dart';

/// مدرسہ 360 - ایپ تھیم
/// App Theme Configuration with RTL Support
class AppTheme {
  AppTheme._();

  /// Per-slot text-theme colours.
  ///
  /// [AppTypography] styles carry NO on-surface colour (phase 7): the
  /// theme supplies it per brightness, and direct style uses inherit
  /// the ambient DefaultTextStyle colour. [primary] is the main text
  /// colour, [secondary] the muted text colour (bodySmall, labelMedium,
  /// labelSmall) — the same split the styles hardcoded before.
  static TextTheme _textTheme({
    required Color primary,
    required Color secondary,
  }) {
    return TextTheme(
      headlineLarge: AppTypography.headingLarge.copyWith(color: primary),
      headlineMedium: AppTypography.headingMedium.copyWith(color: primary),
      headlineSmall: AppTypography.headingSmall.copyWith(color: primary),
      titleLarge: AppTypography.titleLarge.copyWith(color: primary),
      titleMedium: AppTypography.titleMedium.copyWith(color: primary),
      titleSmall: AppTypography.titleSmall.copyWith(color: primary),
      bodyLarge: AppTypography.bodyLarge.copyWith(color: primary),
      bodyMedium: AppTypography.bodyMedium.copyWith(color: primary),
      bodySmall: AppTypography.bodySmall.copyWith(color: secondary),
      labelLarge: AppTypography.labelLarge.copyWith(color: primary),
      labelMedium: AppTypography.labelMedium.copyWith(color: secondary),
      labelSmall: AppTypography.labelSmall.copyWith(color: secondary),
    );
  }

  /// Scrollbar styling (phase 12 desktop audit). On desktop the thumb
  /// is always visible, thick enough to grab with a mouse, and coloured
  /// with the AA outline tokens (lightOutline 3.45:1 on white,
  /// darkOutline 4.04:1 on darkSurface) — the framework default is a
  /// thin, faint bar that PC users could not find or drag. On phones
  /// the thumb stays transient, exactly as before.
  static ScrollbarThemeData _scrollbarTheme({required bool dark}) {
    final isDesktop = !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.windows ||
            defaultTargetPlatform == TargetPlatform.macOS ||
            defaultTargetPlatform == TargetPlatform.linux);
    final thumb = dark ? AppColors.darkOutline : AppColors.lightOutline;
    return ScrollbarThemeData(
      thumbVisibility: WidgetStatePropertyAll(isDesktop),
      trackVisibility: WidgetStatePropertyAll(isDesktop),
      thickness: const WidgetStatePropertyAll(10),
      radius: const Radius.circular(5),
      thumbColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.hovered) ||
                states.contains(WidgetState.dragged)
            ? thumb
            : thumb.withValues(alpha: 0.75),
      ),
      trackColor: WidgetStatePropertyAll(
        (dark ? AppColors.darkDivider : AppColors.divider)
            .withValues(alpha: 0.35),
      ),
      interactive: true,
    );
  }

  /// Dialog / sheet / popup / switch themes (UI medium audit
  /// 2026-12-13): these four were missing, so raw AlertDialogs,
  /// bottom sheets, popup menus and switches fell back to seed-scheme
  /// defaults — wrong surface in dark mode, non-Nastaleeq menu text,
  /// and a switch track that ignored the brand palette. One helper
  /// per component, parameterised by brightness, so light and dark
  /// cannot drift apart.
  static DialogThemeData _dialogTheme({required bool dark}) {
    return DialogThemeData(
      backgroundColor: dark ? AppColors.darkSurface : AppColors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 6,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      titleTextStyle: AppTypography.titleLarge.copyWith(
        color: dark ? AppColors.darkTextPrimary : AppColors.textPrimary,
      ),
      contentTextStyle: AppTypography.bodyMedium.copyWith(
        color: dark ? AppColors.darkTextPrimary : AppColors.textPrimary,
      ),
    );
  }

  static BottomSheetThemeData _bottomSheetTheme({required bool dark}) {
    return BottomSheetThemeData(
      backgroundColor: dark ? AppColors.darkSurface : AppColors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 6,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      showDragHandle: true,
      dragHandleColor: dark ? AppColors.darkOutline : AppColors.lightOutline,
    );
  }

  static PopupMenuThemeData _popupMenuTheme({required bool dark}) {
    return PopupMenuThemeData(
      color: dark ? AppColors.darkSurface : AppColors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 6,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      textStyle: AppTypography.bodyMedium.copyWith(
        color: dark ? AppColors.darkTextPrimary : AppColors.textPrimary,
      ),
      labelTextStyle: WidgetStatePropertyAll(
        AppTypography.bodyMedium.copyWith(
          color: dark ? AppColors.darkTextPrimary : AppColors.textPrimary,
        ),
      ),
    );
  }

  static SwitchThemeData _switchTheme({required bool dark}) {
    // Selected: brand fill (primary in light, primaryLight in dark —
    // primary as a small fill on darkSurface is ~2.3:1) with a white /
    // deep-green thumb. Unselected: outline track so the off state
    // still reads as a control, muted thumb.
    final selectedTrack = dark ? AppColors.primaryLight : AppColors.primary;
    final outline = dark ? AppColors.darkOutline : AppColors.lightOutline;
    return SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) {
          return outline.withValues(alpha: 0.5);
        }
        if (states.contains(WidgetState.selected)) {
          return dark ? const Color(0xFF062B27) : Colors.white;
        }
        return dark ? AppColors.darkTextSecondary : AppColors.textSecondary;
      }),
      trackColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) {
          return outline.withValues(alpha: 0.25);
        }
        if (states.contains(WidgetState.selected)) return selectedTrack;
        return outline.withValues(alpha: 0.35);
      }),
      trackOutlineColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return Colors.transparent;
        }
        return outline;
      }),
    );
  }

  /// Light Theme (Primary Theme)
  static ThemeData get lightTheme {
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,

      // Default font — Nafees Nastaleeq. Every text element that does
      // not declare its own family (labels, hints, dialogs, dropdowns,
      // tooltips, buttons, …) inherits this, so all text in the app
      // renders in Nastaleeq (binding rule, user 2026-12-11; supersedes
      // REG-P4-004). Every AppTypography style uses Nafees as its
      // primary family with Noto Naskh Arabic as the glyph fallback
      // only (Nafees has no Latin letters — see app_typography.dart).
      fontFamily: AppTypography.nastaliqFamily,

      // Color Scheme
      colorScheme: ColorScheme.fromSeed(
        seedColor: AppColors.primary,
        brightness: Brightness.light,
        primary: AppColors.primary,
        onPrimary: Colors.white,
        secondary: AppColors.primaryLight,
        onSecondary: Colors.white,
        surface: AppColors.surface,
        onSurface: AppColors.textPrimary,
        onSurfaceVariant: AppColors.textSecondary,
        error: AppColors.error,
        onError: Colors.white,
        // Phase 11: divider #BDBDBD is 1.88:1 on white — input and
        // chip boundaries were effectively invisible in light mode
        // (mirror of the phase-10 dark finding). lightOutline is
        // 3.45:1 on white, 3.25:1 on the mint background.
        // dividerColor below stays divider: separators stay subtle,
        // boundaries show.
        outline: AppColors.lightOutline,
      ),

      // Divider colour (explicit — the theme lookup the migration uses).
      dividerColor: AppColors.divider,

      // Scaffold
      scaffoldBackgroundColor: AppColors.background,

      // AppBar Theme
      appBarTheme: AppBarTheme(
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        elevation: 0,
        centerTitle: true,
        titleTextStyle: AppTypography.appBarTitle,
        iconTheme: const IconThemeData(color: Colors.white),
      ),

      // Bottom Navigation Bar Theme
      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        backgroundColor: AppColors.surface,
        selectedItemColor: AppColors.primary,
        unselectedItemColor: AppColors.textSecondary,
        type: BottomNavigationBarType.fixed,
        elevation: 8,
        selectedLabelStyle: AppTypography.navLabel,
        unselectedLabelStyle: AppTypography.navLabel,
      ),

      // M3 Navigation Bar Theme — same Nastaleeq labels as the legacy bar.
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: AppColors.surface,
        indicatorColor: AppColors.primary.withValues(alpha: 0.12),
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return AppTypography.navLabel.copyWith(
            color: selected ? AppColors.primary : AppColors.textSecondary,
            fontWeight: selected ? FontWeight.bold : FontWeight.normal,
          );
        }),
      ),

      // Card Theme
      cardTheme: CardThemeData(
        color: AppColors.surface,
        elevation: 2,
        margin: const EdgeInsets.all(8),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
      ),

      // Tab Bar Theme — brand indicator + selected label (dark theme
      // mirrors with primaryLight). Phase 11: labels use the centred
      // single-line style so Nastaleeq ink sits in the middle of the
      // 48dp tab instead of high in its line box.
      // Screens must not override indicatorColor locally (phase 10:
      // the hardcoded primary indicator was 2.35:1 in dark mode).
      tabBarTheme: TabBarThemeData(
        indicatorColor: AppColors.primary,
        labelColor: AppColors.primary,
        unselectedLabelColor: AppColors.textSecondary,
        labelStyle: AppTypography.labelCentered
            .copyWith(color: AppColors.primary, fontWeight: FontWeight.w600),
        unselectedLabelStyle: AppTypography.labelCentered
            .copyWith(color: AppColors.textSecondary),
      ),

      // Elevated Button Theme — Warm Action Orange for primary CTAs (10%).
      // accentDark keeps white label text at AA contrast (5.02:1).
      // Labels use buttonNastaliq so every Urdu button renders in
      // Nafees Nastaleeq (the M360 button language).
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: AppColors.accentDark,
          foregroundColor: Colors.white,
          elevation: 2,
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          textStyle: AppTypography.buttonNastaliq,
        ),
      ),

      // Text Button Theme — Nastaleeq labels in the primary colour,
      // matching the M360 tertiary button language.
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: AppColors.primary,
          textStyle:
              AppTypography.labelCentered.copyWith(color: AppColors.primary),
        ),
      ),

      // Outlined Button Theme — same Nastaleeq label language.
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.primary,
          textStyle:
              AppTypography.labelCentered.copyWith(color: AppColors.primary),
        ),
      ),

      // Chip Theme — short Urdu chip labels in Nafees Nastaleeq,
      // optically centred (phase 11). Selected state explicit (was
      // seed-scheme defaults): primary tint + primary checkmark
      // (5.10:1 on the tint) + visible side, mirroring dark.
      chipTheme: ChipThemeData(
        // Deep audit UI-Low: default chips were ~32dp tall, below the
        // 44dp tap floor. Vertical padding lifts every chip in the app
        // (139 sites) to ~45dp without per-screen edits.
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
        labelStyle:
            AppTypography.labelCentered.copyWith(color: AppColors.textPrimary),
        backgroundColor: AppColors.surface,
        selectedColor: AppColors.primary.withValues(alpha: 0.15),
        checkmarkColor: AppColors.primary,
        side: const BorderSide(color: AppColors.lightOutline),
      ),

      // Floating Action Button Theme — Warm Action Orange.
      // accentDark keeps the white icon at AA contrast (5.02:1).
      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        backgroundColor: AppColors.accentDark,
        foregroundColor: Colors.white,
        elevation: 4,
      ),

      // Input Decoration Theme
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColors.surface,
        // Phase 11: field boundaries use lightOutline (3.45:1), not
        // divider (1.88:1 — fields had no visible edge in light).
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.lightOutline),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.lightOutline),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.primary, width: 2),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.error),
        ),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        labelStyle:
            AppTypography.labelCentered.copyWith(color: AppColors.textPrimary),
        hintStyle: AppTypography.labelCentered
            .copyWith(color: AppColors.textSecondary),
      ),

      // ListTile Theme
      listTileTheme: ListTileThemeData(
        // Dense tiles must still clear the 44dp tap floor (UI-Low).
        minTileHeight: 48,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        titleTextStyle:
            AppTypography.titleMedium.copyWith(color: AppColors.textPrimary),
        subtitleTextStyle:
            AppTypography.bodySmall.copyWith(color: AppColors.textSecondary),
        tileColor: AppColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
        ),
      ),

      // Divider Theme
      dividerTheme: const DividerThemeData(
        color: AppColors.divider,
        thickness: 1,
        space: 1,
      ),

      // Text Theme with Urdu Font — colours per slot (phase 7: the
      // styles themselves carry no colour; see _textTheme).
      textTheme: _textTheme(
        primary: AppColors.textPrimary,
        secondary: AppColors.textSecondary,
      ),

      // Icon Theme
      iconTheme: const IconThemeData(
        color: AppColors.textPrimary,
        size: 24,
      ),

      scrollbarTheme: _scrollbarTheme(dark: false),
      dialogTheme: _dialogTheme(dark: false),
      bottomSheetTheme: _bottomSheetTheme(dark: false),
      popupMenuTheme: _popupMenuTheme(dark: false),
      switchTheme: _switchTheme(dark: false),

      // Snackbar Theme
      snackBarTheme: SnackBarThemeData(
        backgroundColor: AppColors.textPrimary,
        contentTextStyle:
            AppTypography.bodyMedium.copyWith(color: Colors.white),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
        ),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  /// Dark Theme (phase 7).
  ///
  /// Same structure, font and layout as [lightTheme]; only the surfaces
  /// and text colours change to the dark green-charcoal palette
  /// ([AppColors.darkBackground] / [AppColors.darkSurface] /
  /// [AppColors.darkTextPrimary] / [AppColors.darkTextSecondary]).
  /// Every text/background pair is AA (≥ 4.5:1) — see
  /// test/unit/dark_theme_contrast_test.dart.
  ///
  /// Primary-coloured TEXT and icons use [AppColors.primaryLight]
  /// (6.12:1 on darkSurface); [AppColors.primary] itself stays a FILL
  /// colour (app bar background, white text on it is 6.36:1) — it is
  /// ~2.3:1 as text on dark and must never be used that way.
  static ThemeData get darkTheme {
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      fontFamily: AppTypography.nastaliqFamily,

      colorScheme: ColorScheme.fromSeed(
        seedColor: AppColors.primary,
        brightness: Brightness.dark,
        primary: AppColors.primaryLight,
        onPrimary: const Color(0xFF062B27),
        secondary: AppColors.primaryLight,
        onSecondary: const Color(0xFF062B27),
        surface: AppColors.darkSurface,
        onSurface: AppColors.darkTextPrimary,
        onSurfaceVariant: AppColors.darkTextSecondary,
        error: const Color(0xFFFFB4AB),
        onError: const Color(0xFF690005),
        // Phase 10: darkDivider is 1.39:1 on darkSurface — input and
        // chip boundaries were effectively invisible. darkOutline is
        // 4.04:1 (above the 3:1 non-text bar). dividerColor below
        // stays darkDivider: separators stay subtle, boundaries show.
        outline: AppColors.darkOutline,
      ),

      // Divider colour (explicit — the theme lookup the migration uses).
      dividerColor: AppColors.darkDivider,

      scaffoldBackgroundColor: AppColors.darkBackground,

      appBarTheme: AppBarTheme(
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        elevation: 0,
        centerTitle: true,
        titleTextStyle: AppTypography.appBarTitle,
        iconTheme: const IconThemeData(color: Colors.white),
      ),

      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        backgroundColor: AppColors.darkSurface,
        selectedItemColor: AppColors.primaryLight,
        unselectedItemColor: AppColors.darkNavUnselected,
        type: BottomNavigationBarType.fixed,
        elevation: 8,
        selectedLabelStyle: AppTypography.navLabel,
        unselectedLabelStyle: AppTypography.navLabel,
      ),

      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: AppColors.darkSurface,
        indicatorColor: AppColors.primaryLight.withValues(alpha: 0.16),
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return AppTypography.navLabel.copyWith(
            color:
                selected ? AppColors.primaryLight : AppColors.darkNavUnselected,
            fontWeight: selected ? FontWeight.bold : FontWeight.normal,
          );
        }),
      ),

      cardTheme: CardThemeData(
        color: AppColors.darkSurface,
        elevation: 2,
        margin: const EdgeInsets.all(8),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
      ),

      // Tab Bar Theme (phase 10) — selected tab reads brand-bright,
      // matching the bottom nav; the old hardcoded primary indicator
      // on screens measured 2.35:1 on dark surfaces. Phase 11:
      // centred single-line label style, mirroring light.
      tabBarTheme: TabBarThemeData(
        indicatorColor: AppColors.primaryLight,
        labelColor: AppColors.primaryLight,
        unselectedLabelColor: AppColors.darkNavUnselected,
        labelStyle: AppTypography.labelCentered.copyWith(
            color: AppColors.primaryLight, fontWeight: FontWeight.w600),
        unselectedLabelStyle: AppTypography.labelCentered
            .copyWith(color: AppColors.darkNavUnselected),
      ),

      // Date picker (phase 10) — the today ring follows the bright
      // primary; the header/selected-day fills stay brand primary
      // with white text (see m360_date.dart).
      datePickerTheme: const DatePickerThemeData(
        todayBorder: BorderSide(color: AppColors.primaryLight),
      ),

      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: AppColors.accentDark,
          foregroundColor: Colors.white,
          elevation: 2,
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          textStyle: AppTypography.buttonNastaliq,
        ),
      ),

      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: AppColors.primaryLight,
          textStyle: AppTypography.labelCentered
              .copyWith(color: AppColors.primaryLight),
        ),
      ),

      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.primaryLight,
          textStyle: AppTypography.labelCentered
              .copyWith(color: AppColors.primaryLight),
        ),
      ),

      chipTheme: ChipThemeData(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
        labelStyle: AppTypography.labelCentered
            .copyWith(color: AppColors.darkTextPrimary),
        // Phase 10: selected chips were a 12–15% primary tint
        // (1.12:1 against the card — indistinguishable from
        // unselected). Bright tint + bright checkmark + visible side.
        backgroundColor: AppColors.darkSurface,
        selectedColor: AppColors.primaryLight.withValues(alpha: 0.22),
        checkmarkColor: AppColors.primaryLight,
        side: const BorderSide(color: AppColors.darkOutline),
      ),

      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        backgroundColor: AppColors.accentDark,
        foregroundColor: Colors.white,
        elevation: 4,
      ),

      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColors.darkSurface,
        // Phase 10: field boundaries use darkOutline (4.04:1), not
        // darkDivider (1.39:1 — fields had no visible edge in dark).
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.darkOutline),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.darkOutline),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.primaryLight, width: 2),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.errorLight),
        ),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        labelStyle: AppTypography.labelCentered
            .copyWith(color: AppColors.darkTextPrimary),
        hintStyle: AppTypography.labelCentered
            .copyWith(color: AppColors.darkTextSecondary),
      ),

      listTileTheme: ListTileThemeData(
        // Dense tiles must still clear the 44dp tap floor (UI-Low).
        minTileHeight: 48,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        titleTextStyle: AppTypography.titleMedium
            .copyWith(color: AppColors.darkTextPrimary),
        subtitleTextStyle: AppTypography.bodySmall
            .copyWith(color: AppColors.darkTextSecondary),
        tileColor: AppColors.darkSurface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
        ),
      ),

      dividerTheme: const DividerThemeData(
        color: AppColors.darkDivider,
        thickness: 1,
        space: 1,
      ),

      textTheme: _textTheme(
        primary: AppColors.darkTextPrimary,
        secondary: AppColors.darkTextSecondary,
      ),

      iconTheme: const IconThemeData(
        color: AppColors.darkTextPrimary,
        size: 24,
      ),

      scrollbarTheme: _scrollbarTheme(dark: true),
      dialogTheme: _dialogTheme(dark: true),
      bottomSheetTheme: _bottomSheetTheme(dark: true),
      popupMenuTheme: _popupMenuTheme(dark: true),
      switchTheme: _switchTheme(dark: true),

      // Inverted snackbar: light surface + dark text, so it stands out
      // against the dark background.
      snackBarTheme: SnackBarThemeData(
        backgroundColor: AppColors.darkTextPrimary,
        contentTextStyle:
            AppTypography.bodyMedium.copyWith(color: AppColors.darkBackground),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
        ),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }
}
