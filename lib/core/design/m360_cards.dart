import 'package:flutter/material.dart';

import 'package:madrasa_360/core/constants/app_colors.dart';
import 'package:madrasa_360/core/constants/app_typography.dart';

import 'design_tokens.dart';
import 'm360_buttons.dart';
import 'm360_ltr.dart';

/// مدرسہ 360 — کارڈز
/// Card surfaces. Titles and body text in Nastaleeq.
///
/// * [M360Card] — static content surface.
/// * [M360TappableCard] — card with an ink ripple and tap handler.
/// * [M360StatCard] — metric + Urdu label + optional trend and an optional
///   action button (stats are never wallpaper: the action slot is the norm).
/// * [M360SectionHeader] — screen-section title row with optional action.
class M360Card extends StatelessWidget {
  /// Creates a static content card.
  const M360Card({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(M360Spacing.md),
    this.margin = EdgeInsets.zero,
    this.elevation = M360Elevation.sm,
    this.borderColor,
    this.borderRadius = M360Radius.md,
    this.semanticLabel,
  });

  /// Card content.
  final Widget child;

  /// Inner padding; defaults to 16 all around.
  final EdgeInsetsGeometry padding;

  /// Outer margin; defaults to none (parents own the gutters).
  final EdgeInsetsGeometry margin;

  /// Material elevation.
  final double elevation;

  /// Optional hairline border color (e.g. [AppColors.gold] for highlights).
  final Color? borderColor;

  /// Corner radius; defaults to [M360Radius.md].
  final double borderRadius;

  /// Accessibility label for the card region.
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final card = Card(
      margin: margin,
      elevation: elevation,
      color: Theme.of(context).colorScheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(borderRadius),
        side: borderColor == null
            ? BorderSide.none
            : BorderSide(color: context.fg(borderColor!), width: 1),
      ),
      child: Padding(padding: padding, child: child),
    );
    if (semanticLabel == null) return card;
    return Semantics(
      container: true,
      label: semanticLabel,
      child: card,
    );
  }
}

/// Card with a Material ink ripple; use for rows/tiles that navigate.
class M360TappableCard extends StatelessWidget {
  /// Creates a tappable card.
  const M360TappableCard({
    super.key,
    required this.child,
    required this.onTap,
    this.padding = const EdgeInsets.all(M360Spacing.md),
    this.margin = EdgeInsets.zero,
    this.elevation = M360Elevation.sm,
    this.semanticLabel,
  });

  /// Card content.
  final Widget child;

  /// Null disables the ripple.
  final VoidCallback? onTap;

  /// Inner padding.
  final EdgeInsetsGeometry padding;

  /// Outer margin.
  final EdgeInsetsGeometry margin;

  /// Material elevation.
  final double elevation;

  /// Accessibility label; defaults to none (content should self-describe).
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(M360Radius.md),
    );
    final card = Card(
      margin: margin,
      elevation: elevation,
      color: Theme.of(context).colorScheme.surface,
      shape: shape,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(M360Radius.md),
        child: Padding(padding: padding, child: child),
      ),
    );
    // With a custom label, exclude the inner content semantics so the
    // card is announced once (deep audit UI-Low); without one, the
    // content self-describes and only the button role is added.
    if (semanticLabel == null) {
      return Semantics(
        button: onTap != null,
        enabled: onTap != null,
        child: card,
      );
    }
    return Semantics(
      button: onTap != null,
      enabled: onTap != null,
      label: semanticLabel,
      onTap: onTap,
      child: ExcludeSemantics(child: card),
    );
  }
}

/// Metric card: big value, Urdu label, optional trend line and action.
///
/// Horizontal layout: tinted icon circle, then a label/value column. Radius
/// 16 ([M360Radius.lg]) — not the generic card radius — with an optional
/// subtitle/trend/action slot.
/// The value and the label render in Nastaleeq.
/// [actionLabel]/[onAction] render a text button — prefer wiring a real
/// action («تفصیل دیکھیں») over a decorative stat.
class M360StatCard extends StatelessWidget {
  /// Creates a stat card.
  const M360StatCard({
    super.key,
    required this.value,
    required this.label,
    this.icon,
    this.iconBackground,
    this.trendText,
    this.trendUp,
    this.actionLabel,
    this.onAction,
    this.valueColor,
    this.semanticLabel,
  });

  /// The metric itself, e.g. «1,250» or «₨ 45,000».
  final String value;

  /// Urdu label under the metric, e.g. «کل طلبہ».
  final String label;

  /// Optional leading icon in a tinted circle.
  final IconData? icon;

  /// Tint behind [icon]; defaults to a light teal.
  final Color? iconBackground;

  /// Optional trend caption, e.g. «+5% اس ماہ».
  final String? trendText;

  /// Trend direction; null hides the trend arrow.
  final bool? trendUp;

  /// Optional action label, e.g. «تفصیل دیکھیں».
  final String? actionLabel;

  /// Action handler; the button only renders when both this and
  /// [actionLabel] are provided.
  final VoidCallback? onAction;

  /// Metric color; null (default) resolves to the theme's onSurface.
  final Color? valueColor;

  /// Accessibility label; defaults to «label: value».
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final hasAction = actionLabel != null && onAction != null;
    return LayoutBuilder(
      builder: (context, constraints) {
        // Narrow cards (< 220dp) put icon + label on the top row and
        // the value on its own full-width row below (sweep W3 A1):
        // beside the icon the value had only ~70dp at a 158dp cell /
        // ~56dp at 144dp, so a lakh value («1,25,000 روپے») hit the
        // shrink floor and ellipsized. Full card width (126dp / 112dp
        // after padding) fits it above the floor. The icon circle
        // shrinks to 28dp and card padding to 12dp in this layout so
        // the label keeps ~102dp / ~88dp (82dp in the fees summary's
        // double-gutter cell) — «واجب الادا ریکارڈ» (78.5dp),
        // «Suspended» (83dp) and «Students» stay one line and «Total
        // madrasas» wraps cleanly to two instead of breaking
        // mid-word or truncating (measured, real fonts);
        // total height stays inside the grid floor (M360StatGrid
        // narrow cells, 183dp). Wide cards keep the horizontal
        // layout exactly as before.
        final narrow = constraints.maxWidth < 220;
        // Phase 10: icon, tint and value resolve by brightness — raw
        // primary/error on a dark card measured 2.35:1 / 2.66:1 (the
        // user's dark screenshots). Light mode is the identity.
        final iconWidget = icon == null
            ? null
            : Container(
                width: narrow ? 28 : M360TouchTarget.minHeight,
                height: narrow ? 28 : M360TouchTarget.minHeight,
                decoration: BoxDecoration(
                  color: context.fg(iconBackground ??
                      AppColors.primary.withValues(alpha: 0.12)),
                  shape: BoxShape.circle,
                ),
                child: Icon(icon,
                    color: context.fg(AppColors.primary),
                    size: narrow ? 16 : 24),
              );
        // A value must never wrap mid-number: shrink it to fit rather
        // than breaking it across lines. Height 2.0: the value is
        // Nastaleeq (binding rule, user 2026-12-11) and Nastaleeq
        // glyphs collide below ~1.9x line height — the old 1.4 was
        // sized for Naskh. The grid floor (M360StatGrid) is measured
        // with this height; keep the two in sync.
        // Value/label are covered by the card's semanticLabel
        // (label: value); exclude them so TalkBack does not announce
        // the metric twice. Trend/action keep their own semantics.
        // Wave H3: floor-bounded shrink — a long value at 360dp /
        // scale 2.0 ellipsizes at a readable size instead of
        // FittedBox-collapsing below the Nastaleeq floor.
        final valueText = ExcludeSemantics(
          child: M360ScaleDownText(
            value,
            // Phone check 14 Dec 2026: «4,050 روپے» ellipsized beside
            // the icon at the default 0.75 floor («…4,050 ر»). A stat
            // value is short and numeric — allow deeper shrink; the
            // 15sp effective floor still guards readability.
            minScale: 0.45,
            style: AppTypography.bodyLarge.copyWith(
              fontSize: 28,
              fontWeight: FontWeight.w700,
              color: valueColor == null
                  ? Theme.of(context).colorScheme.onSurface
                  : context.fg(valueColor!),
              height: 2.0,
            ),
          ),
        );
        final labelText = ExcludeSemantics(
          child: Text(
            label,
            textDirection: TextDirection.rtl,
            style: AppTypography.labelNastaliq,
            // Narrow: two lines beside the icon is the height budget
            // (a third line overflows the 183dp grid cell once the
            // full-width value row is added); wide keeps three.
            maxLines: narrow ? 2 : 3,
            overflow: TextOverflow.ellipsis,
          ),
        );
        return M360Card(
          semanticLabel: semanticLabel ?? '$label: $value',
          borderRadius: M360Radius.lg,
          padding: EdgeInsets.all(narrow ? M360Spacing.sm : M360Spacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (narrow) ...[
                Row(
                  children: [
                    if (iconWidget != null) iconWidget,
                    if (iconWidget != null)
                      const SizedBox(width: M360Spacing.xs),
                    Expanded(child: labelText),
                  ],
                ),
                const SizedBox(height: M360Spacing.xxs),
                valueText,
              ] else
                Row(
                  children: [
                    if (iconWidget != null) iconWidget,
                    if (iconWidget != null)
                      const SizedBox(width: M360Spacing.sm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [valueText, labelText],
                      ),
                    ),
                  ],
                ),
              if (trendText != null || hasAction) ...[
                const SizedBox(height: M360Spacing.sm),
                Row(
                  children: [
                    if (trendText != null)
                      Expanded(
                          child: _TrendLine(text: trendText!, up: trendUp)),
                    if (hasAction)
                      M360TertiaryButton(
                        label: actionLabel!,
                        onPressed: onAction,
                      ),
                  ],
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _TrendLine extends StatelessWidget {
  const _TrendLine({required this.text, required this.up});

  final String text;
  final bool? up;

  @override
  Widget build(BuildContext context) {
    final color = up == null
        ? Theme.of(context).colorScheme.onSurfaceVariant
        : context.fg(up! ? AppColors.success : AppColors.error);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (up != null)
          Icon(
            up! ? Icons.trending_up : Icons.trending_down,
            size: 18,
            color: color,
          ),
        if (up != null) const SizedBox(width: M360Spacing.xxs),
        Flexible(
          child: Text(
            text,
            textDirection: TextDirection.rtl,
            style: AppTypography.bodySmall.copyWith(color: color),
            // One line, always: the ellipsis above only takes effect
            // with maxLines set — without it a long caption wrapped to
            // a second line and overflowed the card (phase 4: the
            // taller Nastaleeq value left no slack for it).
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }
}

/// Section title row: Nastaleeq title, optional Nastaleeq subtitle, optional
/// trailing action («سب دیکھیں»).
class M360SectionHeader extends StatelessWidget {
  /// Creates a section header.
  const M360SectionHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.actionLabel,
    this.onAction,
    this.padding = const EdgeInsets.symmetric(
      horizontal: M360Spacing.md,
      vertical: M360Spacing.sm,
    ),
  });

  /// Urdu section title, e.g. «آج کی حاضری».
  final String title;

  /// Optional longer explanation in Nastaleeq.
  final String? subtitle;

  /// Optional trailing action label, e.g. «سب دیکھیں».
  final String? actionLabel;

  /// Trailing action handler; renders only with [actionLabel].
  final VoidCallback? onAction;

  /// Outer padding.
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final hasAction = actionLabel != null && onAction != null;
    return Padding(
      padding: padding,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  textDirection: TextDirection.rtl,
                  style: AppTypography.titleMedium,
                ),
                if (subtitle != null)
                  Text(
                    subtitle!,
                    textDirection: TextDirection.rtl,
                    style: AppTypography.bodySmall,
                  ),
              ],
            ),
          ),
          if (hasAction)
            TextButton(
              onPressed: onAction,
              style: TextButton.styleFrom(
                foregroundColor: context.fg(AppColors.primary),
                textStyle: AppTypography.labelCentered
                    .copyWith(color: context.fg(AppColors.primary)),
                minimumSize: const Size(64, M360TouchTarget.minHeight),
              ),
              child: Text(actionLabel!, textDirection: TextDirection.rtl),
            ),
        ],
      ),
    );
  }
}
