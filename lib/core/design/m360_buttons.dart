import 'package:flutter/material.dart';

import 'package:madrasa_360/core/constants/app_colors.dart';
import 'package:madrasa_360/core/constants/app_typography.dart';
import 'design_tokens.dart';

/// مدرسہ 360 — بٹنز
/// Urdu-first buttons. Labels render in Nastaleeq ([AppTypography.labelCentered]);
/// every button guarantees a 48px minimum touch target and full RTL support.
///
/// Variants:
/// * [M360PrimaryButton] — filled orange, the default call-to-action.
/// * [M360SecondaryButton] — outlined teal, secondary actions.
/// * [M360DangerButton] — filled red, destructive actions.
/// * [M360TertiaryButton] — text button, low-emphasis actions.
/// * [M360IconButton] — 48×48 icon-only button.
/// Button semantics without double-announce (deep audit UI-Low): when
/// no custom [semanticLabel] is given, the visible label Text inside
/// the Material button already announces itself, so the wrapper must
/// not repeat it as a second node. A custom label replaces the inner
/// semantics (excluded) and carries the tap action itself.
Widget _m360ButtonSemantics({
  required String label,
  required String? semanticLabel,
  required bool disabled,
  required VoidCallback? onPressed,
  required Widget child,
}) {
  if (semanticLabel == null || semanticLabel == label) return child;
  return Semantics(
    button: true,
    enabled: !disabled,
    label: semanticLabel,
    onTap: disabled ? null : onPressed,
    child: ExcludeSemantics(child: child),
  );
}

class M360PrimaryButton extends StatelessWidget {
  /// Creates a primary (filled orange) button.
  ///
  /// When [isLoading] is true a spinner replaces the label and the button
  /// is disabled. Set [fullWidth] to stretch across the parent.
  const M360PrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.isLoading = false,
    this.fullWidth = false,
    this.icon,
    this.semanticLabel,
    this.compact = false,
  });

  /// Urdu label, rendered in Nastaleeq.
  final String label;

  /// Null disables the button.
  final VoidCallback? onPressed;

  /// Shows a loading spinner and disables the button.
  final bool isLoading;

  /// Tighter horizontal padding for half-width rows (e.g. the
  /// attendance sticky bar at 360px, where the default lg padding
  /// ellipsised «WhatsApp (1)» beside Save — owner screenshot
  /// 13 Dec). Touch height is unchanged.
  final bool compact;

  /// Stretches the button to the parent width.
  final bool fullWidth;

  /// Optional leading icon (appears at the inline-start, i.e. right in RTL).
  final IconData? icon;

  /// Accessibility label; defaults to [label].
  final String? semanticLabel;

  bool get _disabled => onPressed == null || isLoading;

  @override
  Widget build(BuildContext context) {
    final button = ElevatedButton(
      onPressed: _disabled ? null : onPressed,
      style: ElevatedButton.styleFrom(
        // accentDark: white label text on `#B45309` measures 5.02:1
        // contrast (WCAG AA ≥ 4.5:1) while staying the same
        // warm-action-orange brand accent. (The previous `#D97706`
        // measured 3.19:1 — below AA for normal text.)
        backgroundColor: AppColors.accentDark,
        foregroundColor: AppColors.surface,
        disabledBackgroundColor: _disabledBackground(context),
        disabledForegroundColor: _disabledForeground(context),
        minimumSize: const Size(88, M360TouchTarget.minHeight),
        padding: EdgeInsets.symmetric(
          horizontal: compact ? M360Spacing.sm : M360Spacing.lg,
          vertical: M360Spacing.xs,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(M360Radius.md),
        ),
        textStyle:
            AppTypography.labelCentered.copyWith(color: AppColors.surface),
      ),
      child: _ButtonContent(
        label: label,
        icon: icon,
        isLoading: isLoading,
        spinnerColor: AppColors.surface,
      ),
    );
    return _m360ButtonSemantics(
      label: label,
      semanticLabel: semanticLabel,
      disabled: _disabled,
      onPressed: onPressed,
      child:
          fullWidth ? SizedBox(width: double.infinity, child: button) : button,
    );
  }
}

/// Outlined secondary button — teal border and label on a surface background.
class M360SecondaryButton extends StatelessWidget {
  /// Creates a secondary (outlined) button.
  const M360SecondaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.isLoading = false,
    this.fullWidth = false,
    this.icon,
    this.semanticLabel,
    this.compact = false,
  });

  /// Urdu label, rendered in Nastaleeq.
  final String label;

  /// Null disables the button.
  final VoidCallback? onPressed;

  /// Shows a loading spinner and disables the button.
  final bool isLoading;

  /// Stretches the button to the parent width.
  final bool fullWidth;

  /// Optional leading icon.
  final IconData? icon;

  /// Accessibility label; defaults to [label].
  final String? semanticLabel;

  /// Tighter horizontal padding for half-width rows — see
  /// [M360PrimaryButton.compact].
  final bool compact;

  bool get _disabled => onPressed == null || isLoading;

  @override
  Widget build(BuildContext context) {
    final button = OutlinedButton(
      onPressed: _disabled ? null : onPressed,
      style: OutlinedButton.styleFrom(
        foregroundColor: context.fg(AppColors.primary),
        disabledForegroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
        minimumSize: const Size(88, M360TouchTarget.minHeight),
        padding: EdgeInsets.symmetric(
          horizontal: compact ? M360Spacing.sm : M360Spacing.lg,
          vertical: M360Spacing.xs,
        ),
        side: BorderSide(color: context.fg(AppColors.primary), width: 1.5),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(M360Radius.md),
        ),
        textStyle: AppTypography.labelCentered
            .copyWith(color: context.fg(AppColors.primary)),
      ),
      child: _ButtonContent(
        label: label,
        icon: icon,
        isLoading: isLoading,
        spinnerColor: context.fg(AppColors.primary),
      ),
    );
    return _m360ButtonSemantics(
      label: label,
      semanticLabel: semanticLabel,
      disabled: _disabled,
      onPressed: onPressed,
      child:
          fullWidth ? SizedBox(width: double.infinity, child: button) : button,
    );
  }
}

/// Destructive-action button — filled red, white Nastaleeq label.
class M360DangerButton extends StatelessWidget {
  /// Creates a danger (filled red) button, e.g. «حذف کریں».
  const M360DangerButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.isLoading = false,
    this.fullWidth = false,
    this.icon,
    this.semanticLabel,
  });

  /// Urdu label, rendered in Nastaleeq.
  final String label;

  /// Null disables the button.
  final VoidCallback? onPressed;

  /// Shows a loading spinner and disables the button.
  final bool isLoading;

  /// Stretches the button to the parent width.
  final bool fullWidth;

  /// Optional leading icon.
  final IconData? icon;

  /// Accessibility label; defaults to [label].
  final String? semanticLabel;

  bool get _disabled => onPressed == null || isLoading;

  @override
  Widget build(BuildContext context) {
    final button = ElevatedButton(
      onPressed: _disabled ? null : onPressed,
      style: ElevatedButton.styleFrom(
        backgroundColor: AppColors.error,
        foregroundColor: AppColors.surface,
        disabledBackgroundColor: _disabledBackground(context),
        disabledForegroundColor: _disabledForeground(context),
        minimumSize: const Size(88, M360TouchTarget.minHeight),
        padding: const EdgeInsets.symmetric(
          horizontal: M360Spacing.lg,
          vertical: M360Spacing.xs,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(M360Radius.md),
        ),
        textStyle:
            AppTypography.labelCentered.copyWith(color: AppColors.surface),
      ),
      child: _ButtonContent(
        label: label,
        icon: icon,
        isLoading: isLoading,
        spinnerColor: AppColors.surface,
      ),
    );
    return _m360ButtonSemantics(
      label: label,
      semanticLabel: semanticLabel,
      disabled: _disabled,
      onPressed: onPressed,
      child:
          fullWidth ? SizedBox(width: double.infinity, child: button) : button,
    );
  }
}

/// Low-emphasis text button — teal Nastaleeq label, no fill.
///
/// Use for secondary inline actions like «منسوخ کریں» in dialogs, «مزید
/// دیکھیں» links, and dialog footers. For icon-only actions see
/// [M360IconButton].
class M360TertiaryButton extends StatelessWidget {
  /// Creates a tertiary (text) button.
  ///
  /// When [isLoading] is true a spinner replaces the label and the button
  /// is disabled.
  const M360TertiaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.isLoading = false,
    this.semanticLabel,
    this.icon,
  });

  /// Urdu label, rendered in Nastaleeq.
  final String label;

  /// Null disables the button.
  final VoidCallback? onPressed;

  /// Shows a loading spinner and disables the button.
  final bool isLoading;

  /// Accessibility label; defaults to [label].
  final String? semanticLabel;

  /// Optional leading icon.
  final IconData? icon;

  bool get _disabled => onPressed == null || isLoading;

  @override
  Widget build(BuildContext context) {
    final button = TextButton(
      onPressed: _disabled ? null : onPressed,
      style: TextButton.styleFrom(
        foregroundColor: context.fg(AppColors.primary),
        disabledForegroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
        minimumSize:
            const Size(M360TouchTarget.minWidth, M360TouchTarget.minHeight),
        padding: const EdgeInsets.symmetric(
          horizontal: M360Spacing.md,
          vertical: M360Spacing.xs,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(M360Radius.md),
        ),
        textStyle: AppTypography.labelCentered,
      ),
      child: _ButtonContent(
        label: label,
        icon: icon,
        isLoading: isLoading,
        spinnerColor: context.fg(AppColors.primary),
      ),
    );
    return _m360ButtonSemantics(
      label: label,
      semanticLabel: semanticLabel,
      disabled: _disabled,
      onPressed: onPressed,
      child: button,
    );
  }
}

/// 48×48 icon-only button with an ink ripple and tooltip.
class M360IconButton extends StatelessWidget {
  /// Creates an icon button.
  ///
  /// [tooltip] is required for accessibility — every icon-only button must
  /// announce an Urdu label to screen readers.
  const M360IconButton({
    super.key,
    required this.icon,
    required this.onPressed,
    required this.tooltip,
    this.color = AppColors.primary,
    this.backgroundColor,
  });

  /// The icon to display.
  final IconData icon;

  /// Null disables the button.
  final VoidCallback? onPressed;

  /// Urdu accessibility label and hover tooltip.
  final String tooltip;

  /// Icon color.
  final Color color;

  /// Optional circular background; defaults to transparent.
  final Color? backgroundColor;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      enabled: onPressed != null,
      label: tooltip,
      onTap: onPressed,
      // Tooltip adds its own semantics label; exclude it so TalkBack
      // announces the action once, not twice (deep audit UI-Low).
      child: ExcludeSemantics(
        child: Tooltip(
          message: tooltip,
          child: Material(
            color: backgroundColor ?? Colors.transparent,
            shape: const CircleBorder(),
            child: InkWell(
              onTap: onPressed,
              customBorder: const CircleBorder(),
              child: SizedBox(
                width: M360TouchTarget.minWidth,
                height: M360TouchTarget.minHeight,
                child: Icon(
                  icon,
                  color: onPressed == null
                      ? (Theme.of(context).brightness == Brightness.dark
                          ? AppColors.darkTextSecondary.withValues(alpha: 0.45)
                          : Theme.of(context).dividerColor)
                      : context.fg(color),
                  size: 24,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Shared label / spinner / icon composition for the text buttons.
class _ButtonContent extends StatelessWidget {
  const _ButtonContent({
    required this.label,
    required this.isLoading,
    required this.spinnerColor,
    this.icon,
  });

  final String label;
  final bool isLoading;
  final Color spinnerColor;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    if (isLoading) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(
              strokeWidth: 2.5,
              color: spinnerColor,
            ),
          ),
          const SizedBox(width: M360Spacing.xs),
          // The label must flex like the icon branch below: without it
          // a long Nastaleeq label ("ادائیگی کی تصدیق کریں") overflows
          // its button while saving at 360px.
          Flexible(
            child: Text(
              label,
              textDirection: TextDirection.rtl,
              style: AppTypography.labelCentered
                  // Full-strength label while loading: dimming to
                  // 0.85 measured 4.08:1 on accentDark / 4.43:1 on
                  // error (AA fail); the spinner already signals busy.
                  .copyWith(
                      color:
                          spinnerColor), // fg-guard: ok callers pass surface/on-fill or context.fg colour
              // Truncation chrome (UI medium): a button label is the
              // action's meaning — wrap to two lines, never ellipsis
              // it away. minimumSize keeps the touch target; the
              // button grows taller for the second line.
              maxLines: 2,
              softWrap: true,
              textAlign: TextAlign.center,
            ),
          ),
        ],
      );
    }
    if (icon != null) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 20),
          const SizedBox(width: M360Spacing.xs),
          Flexible(
            child: Text(
              label,
              textDirection: TextDirection.rtl,
              // Truncation chrome (UI medium): a button label is the
              // action's meaning — wrap to two lines, never ellipsis
              // it away. minimumSize keeps the touch target; the
              // button grows taller for the second line.
              maxLines: 2,
              softWrap: true,
              textAlign: TextAlign.center,
            ),
          ),
        ],
      );
    }
    return Text(
      label,
      textDirection: TextDirection.rtl,
      maxLines: 2,
      softWrap: true,
      textAlign: TextAlign.center,
    );
  }
}

/// Disabled filled-button background (phase 11). The old pairing —
/// white label on the divider colour — measured 1.88:1 in light
/// mode: the label was effectively invisible. Disabled controls are
/// WCAG-exempt, but the label should still be readable: light grey
/// fill + secondary text in light (5.34:1), dark divider fill +
/// muted text in dark (3.99:1).
Color _disabledBackground(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
        ? AppColors.darkDivider
        : AppColors.grey200;

/// Disabled filled-button label colour; see [_disabledBackground].
Color _disabledForeground(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
        ? AppColors.darkNavUnselected
        : AppColors.textSecondary;
