/// Phase 10 — dark-mode colour audit.
///
/// The phase-7 dark theme existed, but primary-coloured foregrounds
/// (quick-action icons, stat-card icons, the «نقد رقم» value, the
/// selected bottom-nav item) still resolved to brand [AppColors.primary]
/// #0F6B63 on dark cards — 2.35:1, barely visible in the user's
/// screenshots. Phase 10 routes every foreground role through
/// [AppColors.foreground] / `context.fg`, which is the identity in
/// light mode and maps failing tokens to dark-bright variants in dark.
///
/// This file pins:
/// * the resolver mapping (dark-bright in dark; phase 11 added the
///   light-dark mirror for status tokens that fail AA on white),
/// * AA contrast for every resolved dark foreground on the dark card
///   and on its own badge tint,
/// * the four screenshot defects as widget regressions at 360px,
/// * badge/status-chip rendered colours in dark,
/// * a static guard: no raw failing-colour foreground shape may
///   re-enter lib/ outside the documented allow-list.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_colors.dart';
import 'package:madrasa_360/core/design/m360_badges.dart';
import 'package:madrasa_360/core/design/m360_cards.dart';
import 'package:madrasa_360/core/design/m360_status.dart';
import 'package:madrasa_360/core/services/role_service.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/presentation/shell/mobile_nav.dart';
import 'package:madrasa_360/presentation/widgets/dashboard/dashboard_stat_card.dart';
import 'package:madrasa_360/presentation/widgets/dashboard/quick_actions.dart';
import 'package:madrasa_360/providers/auth_provider.dart';

Future<void> _loadRealFonts() async {
  for (final (family, asset) in [
    ('NafeesNastaleeq', 'assets/fonts/NafeesNastaleeq.ttf'),
    ('NotoNaskhArabic', 'assets/fonts/NotoNaskhArabic-Regular.ttf'),
    ('NotoNaskhArabic', 'assets/fonts/NotoNaskhArabic-Bold.ttf'),
  ]) {
    final loader = FontLoader(family);
    loader.addFont(rootBundle.load(asset));
    await loader.load();
  }
}

/// Composite [fg] (possibly translucent) over [bg].
Color _over(Color fg, Color bg) => Color.alphaBlend(fg, bg);

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  required ThemeMode mode,
}) async {
  final errors = <FlutterErrorDetails>[];
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    errors.add(details);
    previous?.call(details);
  };
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  try {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: mode,
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(body: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
  } finally {
    FlutterError.onError = previous;
  }
  expect(tester.takeException(), isNull);
  expect(errors.where((e) => e.toString().contains('overflowed')), isEmpty);
}

/// Static foreground-colour guard (UI-H3, deep audit 2026-12-13).
///
/// The phase-10 guard only matched three single-line shapes
/// (`copyWith(color: AppColors.x)`, `foregroundColor:`, `labelColor:`)
/// with a token list that missed warning/pending/leave/accent/gold —
/// so ~20 variable-passed foregrounds (`Icon(color: color)`,
/// `copyWith(color: accent)`, multi-line `copyWith(\n color:
/// AppColors.warning)`) sailed through, warning text at 2.16:1 among
/// them. This scanner covers foreground CONTEXTS:
///
/// * `Icon(... color: <raw token | colour variable>)`, same-line and
///   multi-line (colour line within 3 lines below `Icon(`),
/// * text styles: `copyWith(color: ...)` / `TextStyle(color: ...)`,
///   same-line and multi-line,
/// * `foregroundColor:` / `labelColor:` / `unselectedLabelColor:` /
///   `selectedItemColor:` / `checkmarkColor:` with a raw token or a
///   colour variable,
/// * raw hex `Color(0x...)` in any of those contexts,
/// * Wave H: `Colors.*` literals in those contexts — the blind spot
///   that shipped `Colors.white70` on primary at 4.01:1 on every
///   dashboard (N-H2). Only full `Colors.white` (on a fixed fill,
///   contrast-asserted in wave_h_contrast_test) and
///   `Colors.transparent` pass; translucent white below 0.85 alpha,
///   `Colors.grey[N]`, `Colors.black54`, `Colors.deepOrange` etc.
///   are flagged,
/// * Wave H: map/index lookups (`color: palette[status]`) and ANY
///   bare colour variable (not just the old closed name list) in
///   those contexts, unless the variable is assigned from a
///   resolver in the same file (`context.fg`, `AppColors.foreground`,
///   `AppColors.onColorFor`, theme `colorScheme`).
/// * Wave H: a bare `color: map[key]` parameter pass is flagged too
///   (the old guard trusted every bare `color:`); components that
///   resolve internally carry a justified `fg-guard: ok` comment.
///
/// A bare `color: AppColors.x,` parameter pass is NOT flagged: stat
/// cards, badges, chips and M360IconButton resolve their colour
/// parameter through `context.fg` internally (verified in
/// m360_cards/m360_badges/m360_buttons/quick_actions). Variables
/// already assigned from `context.fg(...)` in the same file, and the
/// conventional resolved names `fg`/`foreground`, are not flagged.
/// A line carrying `// fg-guard: ok <reason>` is exempt (e.g. an icon
/// on a fixed white circle, where fg() would break dark mode).
List<String> findRawForegroundViolations(String path, String source) {
  const fail =
      r'(primary|primaryDark|error|absent|pastDue|accentDark|textSecondary|textPrimary|success|present|paid|info|late|warning|pending|leave|accent|gold)';
  final rawToken = RegExp('AppColors\\.$fail\\b');
  final rawHex = RegExp(r'(?:const\s+)?Color\(0x[0-9A-Fa-f]+');

  // Variables resolved in this file: context.fg / AppColors.foreground
  // / AppColors.onColorFor / theme colorScheme assignments.
  final resolved = <String>{'fg', 'foreground'};
  for (final m in RegExp(
          r'(\w+)\s*=[^;]*?(?:\.fg\(|AppColors\.foreground\(|AppColors\.onColorFor\(|colorScheme\b|_accessibleForeground\()',
          dotAll: true)
      .allMatches(source)) {
    resolved.add(m.group(1)!);
  }

  bool isRawValue(String value) {
    final v = value.trim();
    if (v.contains('.fg(') || v.contains('AppColors.foreground(')) {
      return false;
    }
    if (rawToken.hasMatch(v) || rawHex.hasMatch(v)) return true;
    // Colors.* literals (Wave H / N-H2): only full white on a fixed
    // fill and transparent pass. Translucent white needs >= 0.85
    // alpha to stay AA on the brand fills (0.85 on primary is
    // 5.10:1; white70 was 4.01:1).
    final colorsUse = RegExp(r'(?<![A-Za-z])Colors\.(\w+)').firstMatch(v);
    if (colorsUse != null) {
      final name = colorsUse.group(1)!;
      if (name == 'transparent') return false;
      if (name == 'white') {
        final alpha = RegExp(r'withValues\(alpha:\s*([0-9.]+)').firstMatch(v);
        if (alpha == null) return false;
        return double.parse(alpha.group(1)!) < 0.85;
      }
      return true;
    }
    // Any bare variable / member / map lookup not resolved above.
    // Theme/context/AppColors roots are theme- or token-derived.
    final root = RegExp(r'^([A-Za-z_]\w*)').firstMatch(v);
    if (root != null) {
      final name = root.group(1)!;
      const safeRoots = {'AppColors', 'Theme', 'context', 'ctx'};
      if (!safeRoots.contains(name) && !resolved.contains(name)) {
        // Only flag plain variable/member/lookup shapes, not calls
        // or ternaries whose branches are checked on their own lines.
        if (RegExp(
                r'^[A-Za-z_]\w*(\.\w+)?(\[[^\]]*\])?(\.withValues\([^)]*\))?$')
            .hasMatch(v)) {
          return true;
        }
      }
    }
    return false;
  }

  final violations = <String>[];
  final lines = source.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (line.contains('fg-guard: ok')) continue;
    // Justification may sit on the line above the colour line.
    if (i > 0 && lines[i - 1].contains('fg-guard: ok')) continue;
    final trimmed = line.trim();
    if (trimmed.startsWith('//')) continue;

    void flag(String shape) =>
        violations.add('$path:${i + 1} [$shape]: $trimmed');

    // Named foreground parameters.
    final named = RegExp(
            r'(foregroundColor|labelColor|unselectedLabelColor|selectedItemColor|checkmarkColor):\s*([^,)]+)')
        .firstMatch(line);
    if (named != null && isRawValue(named.group(2)!)) {
      flag(named.group(1)!);
      continue;
    }

    // Same-line Icon / text-style colour.
    final inline =
        RegExp(r'(?:Icon\([^)]*?|copyWith\(|TextStyle\()color:\s*([^,)]+)')
            .firstMatch(line);
    if (inline != null && isRawValue(inline.group(1)!)) {
      // Inline ternary condition (`color: pinned` / `? branch`):
      // judge the branches, not the condition.
      final branches = lines
          .sublist(i + 1, i + 3 <= lines.length ? i + 3 : lines.length)
          .where((l) => RegExp(r'^\s*[?:]').hasMatch(l))
          .map((l) => l.trim().substring(1).trim())
          .toList();
      if (branches.isEmpty || branches.any(isRawValue)) {
        flag('inline-foreground');
        continue;
      }
    }

    // Multi-line: a lone `color: <value>,` whose enclosing widget
    // (within the previous 3 lines) is an Icon or a text style.
    final lone = RegExp(r'^\s*color:\s*([^,]+),?\s*$').firstMatch(line);
    // Ternary split across lines: `color: cond` / `? branch` /
    // `: branch` — the condition is not a colour; check branches.
    final branchLines = lines
        .sublist(i + 1, i + 3 <= lines.length ? i + 3 : lines.length)
        .where((l) => RegExp(r'^\s*[?:]').hasMatch(l))
        .map((l) => l.trim().substring(1).trim())
        .toList();
    final loneRaw = lone != null &&
        !lone.group(1)!.contains('.fg(') &&
        (branchLines.isNotEmpty && !lone.group(1)!.contains('(')
            ? branchLines.any(isRawValue)
            : branchLines.isNotEmpty && lone.group(1)!.trim().startsWith('(')
                ? branchLines.any(isRawValue)
                : isRawValue(lone.group(1)!));
    if (loneRaw) {
      final window = lines.sublist(i >= 3 ? i - 3 : 0, i).join('\n');
      if (RegExp(r'(Icon\(|copyWith\(|TextStyle\()').hasMatch(window) &&
          !window.contains('BoxDecoration(') &&
          !window.contains('decoration:')) {
        flag('multiline-foreground');
        continue;
      }
    }

    // Bare `color: map[key]` parameter pass (Wave H): the receiving
    // component may or may not resolve it — flag unless justified
    // with fg-guard: ok (handled above).
    if (RegExp(r'\bcolor:\s*[A-Za-z_]\w*(\.\w+)?\[[^\]]*\]\s*[,)]')
        .hasMatch(line)) {
      flag('map-lookup-colour');
    }
  }
  return violations;
}

void main() {
  setUpAll(_loadRealFonts);

  group('resolver — light/dark mapping', () {
    const tokens = [
      AppColors.primary,
      AppColors.primaryDark,
      AppColors.accentDark,
      AppColors.error,
      AppColors.success,
      AppColors.info,
      AppColors.textPrimary,
      AppColors.textSecondary,
      AppColors.grey600,
      AppColors.divider,
      AppColors.accent,
      AppColors.warning,
      AppColors.gold,
      AppColors.leave,
    ];

    test('light mode: identity except AA-failing status tokens', () {
      // Phase 11 mirror: success/warning/info/leave/accent/gold as
      // light-mode text measured 1.63–3.12:1 on white, so they map
      // to same-hue dark variants. Every other token is unchanged.
      final lightMapped = {
        AppColors.success: AppColors.successDark,
        AppColors.info: AppColors.infoDark,
        AppColors.accent: AppColors.accentDark,
        AppColors.warning: AppColors.warningDark,
        AppColors.gold: AppColors.goldDark,
        AppColors.leave: AppColors.leaveDark,
      };
      for (final c in tokens) {
        final expected = lightMapped[c] ?? c;
        expect(AppColors.foreground(c, Brightness.light), expected);
        expect(
          AppColors.foreground(c.withValues(alpha: 0.12), Brightness.light),
          expected.withValues(alpha: 0.12),
        );
      }
    });

    test('dark mode maps failing tokens to bright variants', () {
      Color fg(Color c) => AppColors.foreground(c, Brightness.dark);
      expect(fg(AppColors.primary), AppColors.primaryLight);
      expect(fg(AppColors.primaryDark), AppColors.primaryLight);
      expect(fg(AppColors.accentDark), AppColors.accent);
      expect(fg(AppColors.error), AppColors.errorLight);
      expect(fg(AppColors.absent), AppColors.errorLight);
      expect(fg(AppColors.pastDue), AppColors.errorLight);
      expect(fg(AppColors.success), AppColors.successLight);
      expect(fg(AppColors.present), AppColors.successLight);
      expect(fg(AppColors.paid), AppColors.successLight);
      expect(fg(AppColors.info), AppColors.infoLight);
      expect(fg(AppColors.late), AppColors.infoLight);
      expect(fg(AppColors.textPrimary), AppColors.darkTextPrimary);
      expect(fg(AppColors.textSecondary), AppColors.darkTextSecondary);
      expect(fg(AppColors.grey600), AppColors.darkTextSecondary);
      expect(fg(AppColors.divider), AppColors.darkOutline);
      // Already-passing + unknown (tenant) colours pass through.
      expect(fg(AppColors.accent), AppColors.accent);
      expect(fg(AppColors.warning), AppColors.warning);
      expect(fg(const Color(0xFF7B1FA2)), const Color(0xFF7B1FA2));
    });

    test('alpha is preserved so tints resolve', () {
      final tint = AppColors.foreground(
        AppColors.primary.withValues(alpha: 0.12),
        Brightness.dark,
      );
      expect(tint, AppColors.primaryLight.withValues(alpha: 0.12));
    });
  });

  group('dark contrast — every resolved foreground is AA', () {
    const foregrounds = <String, Color>{
      'primary': AppColors.primary,
      'primaryDark': AppColors.primaryDark,
      'accentDark': AppColors.accentDark,
      'error': AppColors.error,
      'success': AppColors.success,
      'info': AppColors.info,
      'textPrimary': AppColors.textPrimary,
      'textSecondary': AppColors.textSecondary,
      'accent': AppColors.accent,
      'warning': AppColors.warning,
      'gold': AppColors.gold,
      'leave': AppColors.leave,
    };

    test('text ≥4.5:1 on dark card and dark background', () {
      for (final entry in foregrounds.entries) {
        final resolved = AppColors.foreground(entry.value, Brightness.dark);
        for (final bg in [AppColors.darkSurface, AppColors.darkBackground]) {
          expect(
            AppColors.contrastRatio(resolved, bg),
            greaterThanOrEqualTo(4.5),
            reason: '${entry.key} resolved on $bg',
          );
        }
      }
    });

    test('icon/text ≥4.5:1 on its own 15% badge tint over the card', () {
      for (final entry in foregrounds.entries) {
        final resolved = AppColors.foreground(entry.value, Brightness.dark);
        final tintBg = _over(
          resolved.withValues(alpha: 0.15),
          AppColors.darkSurface,
        );
        expect(
          AppColors.contrastRatio(resolved, tintBg),
          greaterThanOrEqualTo(4.5),
          reason: '${entry.key} on its tint',
        );
      }
    });

    test('dark outline is a visible boundary (≥3:1), divider is not', () {
      expect(
        AppColors.contrastRatio(AppColors.darkOutline, AppColors.darkSurface),
        greaterThanOrEqualTo(3.0),
      );
      expect(
        AppColors.contrastRatio(AppColors.darkDivider, AppColors.darkSurface),
        lessThan(3.0),
      );
    });

    test('white on brand fills unchanged in both modes', () {
      expect(
        AppColors.contrastRatio(Colors.white, AppColors.primary),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        AppColors.contrastRatio(Colors.white, AppColors.error),
        greaterThanOrEqualTo(4.5),
      );
    });
  });

  group('screenshot regressions at 360px', () {
    testWidgets('1. quick-action icons are bright in dark, primary in light',
        (tester) async {
      final grid = QuickActionGrid(items: [
        QuickActionItem(
            icon: Icons.remove_circle_outline, label: 'خرچ', onTap: () {}),
        QuickActionItem(
            icon: Icons.receipt_long_outlined, label: 'رسید', onTap: () {}),
        QuickActionItem(
            icon: Icons.account_balance_wallet_outlined,
            label: 'فیس',
            color: AppColors.accent,
            onTap: () {}),
      ]);
      await _pump(tester, grid, mode: ThemeMode.dark);
      final darkIcons = tester.widgetList<Icon>(find.byType(Icon)).toList();
      expect(darkIcons[0].color, AppColors.primaryLight);
      expect(darkIcons[1].color, AppColors.primaryLight);
      expect(darkIcons[2].color, AppColors.accent);
      for (final icon in darkIcons) {
        expect(
          AppColors.contrastRatio(icon.color!, AppColors.darkSurface),
          greaterThanOrEqualTo(3.0),
        );
      }
    });

    testWidgets('1b. quick-action icons in light (accent AA-resolved)',
        (tester) async {
      final grid = QuickActionGrid(items: [
        QuickActionItem(
            icon: Icons.remove_circle_outline, label: 'خرچ', onTap: () {}),
        QuickActionItem(
            icon: Icons.account_balance_wallet_outlined,
            label: 'فیس',
            color: AppColors.accent,
            onTap: () {}),
      ]);
      await _pump(tester, grid, mode: ThemeMode.light);
      final lightIcons = tester.widgetList<Icon>(find.byType(Icon)).toList();
      expect(lightIcons[0].color, AppColors.primary);
      // Phase 11: accent as a light-mode icon was 2.45:1 on white;
      // it now resolves to accentDark (5.02:1).
      expect(lightIcons[1].color, AppColors.accentDark);
    });

    testWidgets('2+3. stat-card icon and «نقد رقم» value are bright in dark',
        (tester) async {
      const card = DashboardStatCard(
        icon: Icons.payments_outlined,
        label: 'نقد رقم',
        value: '1,10,500 روپے',
        color: AppColors.primary,
      );
      await _pump(tester, card, mode: ThemeMode.dark);
      final icon = tester.widget<Icon>(find.byType(Icon));
      expect(icon.color, AppColors.primaryLight);
      final value = tester.widget<Text>(find.text('1,10,500 روپے'));
      expect(value.style?.color, AppColors.primaryLight);
      expect(
        AppColors.contrastRatio(value.style!.color!, AppColors.darkSurface),
        greaterThanOrEqualTo(4.5),
      );

      await _pump(tester, card, mode: ThemeMode.light);
      expect(tester.widget<Icon>(find.byType(Icon)).color, AppColors.primary);
      expect(tester.widget<Text>(find.text('1,10,500 روپے')).style?.color,
          AppColors.primary);
    });

    testWidgets('M360StatCard valueColor resolves in dark', (tester) async {
      const card = M360StatCard(
        value: '5,000 روپے',
        label: 'بقایا',
        icon: Icons.hourglass_empty,
        valueColor: AppColors.error,
      );
      await _pump(tester, card, mode: ThemeMode.dark);
      expect(tester.widget<Text>(find.text('5,000 روپے')).style?.color,
          AppColors.errorLight);
      expect(
          tester.widget<Icon>(find.byType(Icon)).color, AppColors.primaryLight);
    });

    testWidgets('4. bottom-nav selected is brighter than unselected in dark',
        (tester) async {
      await _pump(
        tester,
        ProviderScope(
          overrides: [
            userPermissionsProvider.overrideWithValue({
              'students.view',
              'attendance.view',
              'fees.view',
            }),
            activeRoleKeysProvider.overrideWithValue(['accountant']),
          ],
          child: MobileNavBar(
            selectedId: 'dashboard',
            onSelect: (_) {},
            onMore: () {},
          ),
        ),
        mode: ThemeMode.dark,
      );
      final bar =
          tester.widget<BottomNavigationBar>(find.byType(BottomNavigationBar));
      final selected = bar.selectedItemColor!;
      final unselected = bar.unselectedItemColor!;
      expect(selected, AppColors.primaryLight);
      expect(unselected, AppColors.darkNavUnselected);
      expect(
        AppColors.contrastRatio(selected, AppColors.darkSurface),
        greaterThan(AppColors.contrastRatio(unselected, AppColors.darkSurface)),
      );
    });

    testWidgets('badges and status chips render AA colours in dark',
        (tester) async {
      await _pump(
        tester,
        const Wrap(spacing: 8, runSpacing: 8, children: [
          M360Badge.kind(kind: M360BadgeKind.present),
          M360Badge.kind(kind: M360BadgeKind.absent),
          M360Badge.custom(label: 'فعال', color: AppColors.primary),
          M360StatusChip(status: M360Status.active),
          M360StatusChip(status: M360Status.cancelled),
          M360StatusChip(status: M360Status.inactive),
        ]),
        mode: ThemeMode.dark,
      );
      // Every rendered label colour passes AA on the dark card.
      for (final text in tester.widgetList<Text>(find.byType(Text))) {
        final color = text.style?.color;
        if (color == null) continue;
        expect(
          AppColors.contrastRatio(color, AppColors.darkSurface),
          greaterThanOrEqualTo(4.5),
          reason: 'badge label "${text.data}" colour $color',
        );
      }
    });
  });

  group('static guard — no raw failing foreground shapes in lib/', () {
    test('foreground contexts resolve via context.fg (UI-H3)', () {
      // Allow-list: theme definitions (light theme is correct as-is)
      // and the splash fallback tile (white in both modes).
      const allow = {
        'lib/core/theme/app_theme.dart',
        'lib/core/constants/app_colors.dart',
        'lib/presentation/screens/auth/splash_screen.dart',
        // Typography helpers pass the caller's colour through; the
        // call sites are scanned where they choose the colour.
        'lib/core/constants/app_typography.dart',
        // Print/PDF rendering has no theme brightness to resolve.
        'lib/core/reports/pdf_kit.dart',
        'lib/core/reports/urdu_pdf.dart',
      };
      final violations = <String>[];
      for (final entity
          in Directory('lib').listSync(recursive: true).whereType<File>()) {
        final path = entity.path.replaceAll('\\', '/');
        if (!path.endsWith('.dart') || allow.contains(path)) continue;
        violations.addAll(
            findRawForegroundViolations(path, entity.readAsStringSync()));
      }
      expect(violations, isEmpty, reason: violations.join('\n'));
    });

    test('scanner catches planted violations of every shape', () {
      const planted = '''
        Widget build(BuildContext context) => Column(children: [
          Icon(Icons.warning, color: AppColors.warning, size: 20),
          Icon(Icons.group, color: color, size: 20),
          Text('x', style: AppTypography.bodyMedium
              .copyWith(color: accent)),
          Text('y', style: AppTypography.labelNastaliq.copyWith(
            color: AppColors.warning,
          )),
          Icon(
            Icons.check_circle,
            color: AppColors.present,
            size: 20,
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: background),
            onPressed: null,
            child: Text('z'),
          ),
          Icon(Icons.error, color: Color(0xFFB7791F), size: 28),
          // Wave H shapes: Colors.* literals (N-H2 white70 class),
          // map lookups, and bare variables outside the old list.
          Text('d', style: AppTypography.labelNastaliq
              .copyWith(color: Colors.white70)),
          Icon(Icons.calendar_today, color: Colors.white70, size: 16),
          Icon(Icons.group, color: Colors.grey[600], size: 20),
          Text('e', style: AppTypography.bodyMedium
              .copyWith(color: palette[status])),
          Icon(Icons.star, color: brandTone, size: 20),
          SomeCard(color: palette[status]),
          Text('f', style: AppTypography.bodyMedium
              .copyWith(color: Colors.white.withValues(alpha: 0.7))),
          Icon(Icons.pin, color: pinned
              ? AppColors.error
              : Theme.of(context).colorScheme.onSurfaceVariant),
        ]);
      ''';
      final found = findRawForegroundViolations('planted.dart', planted);
      expect(found, hasLength(15), reason: found.join('\n'));
    });

    test('scanner passes resolved and component-parameter colours', () {
      const clean = '''
        Widget build(BuildContext context) {
          final color = context.fg(AppColors.warning);
          return Column(children: [
            Icon(Icons.warning, color: color, size: 20),
            Icon(Icons.check, color: context.fg(AppColors.success)),
            M360StatCard(
              label: 'بقایا',
              value: '0',
              color: AppColors.warning,
            ),
            M360Badge.custom(label: 'زیر التواء', color: AppColors.pending),
            Text('x', style: AppTypography.bodyMedium
                .copyWith(color: fg)),
            // Full white on a fixed fill + AA translucent white pass.
            Text('d', style: AppTypography.labelNastaliq
                .copyWith(color: Colors.white)),
            Text('e', style: AppTypography.labelNastaliq.copyWith(
                color: Colors.white.withValues(alpha: 0.92))),
            Icon(Icons.check, color: Colors.transparent, size: 20),
            // fg-guard: ok receiving badge resolves via context.fg
            SomeBadge(color: palette[status]),
            Icon(Icons.pin, color: pinned
                ? context.fg(AppColors.error)
                : Theme.of(context).colorScheme.onSurfaceVariant),
          ]);
        }
      ''';
      expect(findRawForegroundViolations('clean.dart', clean), isEmpty);
    });
  });
}
