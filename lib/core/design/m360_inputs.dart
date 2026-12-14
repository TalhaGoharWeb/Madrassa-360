import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:madrasa_360/core/constants/app_colors.dart';
import 'package:madrasa_360/core/constants/app_typography.dart';
import 'design_tokens.dart';

/// مدرسہ 360 — ان پٹ فیلڈز
/// Form inputs. Product policy, enforced here by construction:
///
/// * labels → Nastaleeq ([AppTypography.labelNastaliq])
/// * hints → Nastaleeq (never Naskh)
/// * typed text → Nastaleeq ([AppTypography.bodyLarge])
/// * fields are RTL-native: [TextDirection.rtl] with right-aligned text,
///   so Urdu shaping and cursor behaviour are correct even inside an
///   otherwise LTR subtree.
class M360TextField extends StatelessWidget {
  /// Creates a labeled text field.
  const M360TextField({
    super.key,
    required this.label,
    this.hint,
    this.controller,
    this.validator,
    this.onChanged,
    this.onSaved,
    this.onFieldSubmitted,
    this.prefixIcon,
    this.suffixIcon,
    this.obscureText = false,
    this.keyboardType,
    this.textInputAction,
    this.maxLines = 1,
    this.minLines,
    this.enabled = true,
    this.readOnly = false,
    this.autofocus = false,
    this.inputFormatters,
    this.onTap,
    this.latinData = false,
    this.autofillHints,
    this.prefixIconWidget,
    this.suffixIconWidget,
    this.autocorrect = true,
    this.enableSuggestions = true,
    this.textCapitalization = TextCapitalization.none,
    this.maxLength,
    this.initialValue,
    this.errorText,
    this.onEditingComplete,
  });

  /// Urdu field label (Nastaleeq), e.g. «طالب علم کا نام».
  final String label;

  /// Urdu hint (Nastaleeq), e.g. «پورا نام لکھیں».
  final String? hint;

  /// Text controller.
  final TextEditingController? controller;

  /// Validation; return an Urdu message or null when valid.
  final FormFieldValidator<String>? validator;

  /// Change listener.
  final ValueChanged<String>? onChanged;

  /// Form-save handler.
  final FormFieldSetter<String>? onSaved;

  /// Submit-action handler.
  final ValueChanged<String>? onFieldSubmitted;

  /// Icon at the inline-start (right side in RTL).
  final IconData? prefixIcon;

  /// Icon at the inline-end (left side in RTL).
  final IconData? suffixIcon;

  /// Obscure text (passwords).
  final bool obscureText;

  /// Keyboard type.
  final TextInputType? keyboardType;

  /// Keyboard action button.
  final TextInputAction? textInputAction;

  /// Maximum lines; >1 makes a textarea.
  final int? maxLines;

  /// Minimum lines.
  final int? minLines;

  /// Disabled state.
  final bool enabled;

  /// Read-only (e.g. picker-backed fields).
  final bool readOnly;

  /// Autofocus on mount.
  final bool autofocus;

  /// Input formatters.
  final List<TextInputFormatter>? inputFormatters;

  /// Tap handler (used with [readOnly] picker fields).
  final VoidCallback? onTap;

  /// Latin-script data (email, phone, vehicle/roll number, URL):
  /// the field edits LTR with left alignment instead of forcing RTL
  /// cursor/bidi behaviour on Latin text (UI medium, audit
  /// 2026-12-13). Inferred automatically for email/phone/url/
  /// number/password keyboard types when not set explicitly.
  final bool latinData;

  /// Autofill hints (email, telephone, name…); inferred from
  /// [keyboardType] for email/phone when not supplied.
  final List<String>? autofillHints;

  /// Custom prefix widget (e.g. a coloured icon); wins over [prefixIcon].
  final Widget? prefixIconWidget;

  /// Custom suffix widget (e.g. a password visibility toggle);
  /// wins over [suffixIcon]. This slot is what auth/password fields
  /// were missing — they rebuilt raw TextFormFields to get it.
  final Widget? suffixIconWidget;

  /// Autocorrect; off for email/password/code fields.
  final bool autocorrect;

  /// Keyboard suggestions; off for passwords/codes.
  final bool enableSuggestions;

  /// Capitalisation behaviour (codes/serials use characters).
  final TextCapitalization textCapitalization;

  /// Hard length cap (e.g. 6-digit MFA code), counter hidden by the
  /// shared decoration.
  final int? maxLength;

  /// Initial value when no [controller] is supplied (marks entry).
  final String? initialValue;

  /// Inline error shown without a Form validator (marks entry
  /// validates on every keystroke and must not store bad values).
  final String? errorText;

  /// Editing-complete hook (autofill context finish on login).
  final VoidCallback? onEditingComplete;

  @override
  Widget build(BuildContext context) {
    // Latin/digit data edits LTR. Inference is by keyboard INDEX so
    // numberWithOptions(decimal: true) amounts and CNICs count too —
    // equality against TextInputType.number missed decimal variants,
    // leaving every amount field editing RTL (Wave H3 sweep).
    final kbIndex = keyboardType?.index;
    final latin = latinData ||
        kbIndex == TextInputType.emailAddress.index ||
        kbIndex == TextInputType.phone.index ||
        kbIndex == TextInputType.url.index ||
        kbIndex == TextInputType.number.index ||
        kbIndex == TextInputType.visiblePassword.index;
    return TextFormField(
      controller: controller,
      initialValue: initialValue,
      autocorrect: autocorrect,
      enableSuggestions: enableSuggestions,
      textCapitalization: textCapitalization,
      maxLength: maxLength,
      onEditingComplete: onEditingComplete,
      validator: validator,
      onChanged: onChanged,
      onSaved: onSaved,
      onFieldSubmitted: onFieldSubmitted,
      onTap: onTap,
      obscureText: obscureText,
      keyboardType: keyboardType,
      // Next flow by default on single-line fields so a form can be
      // completed from the keyboard; callers override for the last
      // field (done/search/send) where that matters.
      textInputAction: textInputAction ??
          (maxLines == 1 && !obscureText ? TextInputAction.next : null),
      autofillHints: autofillHints ??
          (keyboardType == TextInputType.emailAddress
              ? const [AutofillHints.email]
              : keyboardType == TextInputType.phone
                  ? const [AutofillHints.telephoneNumber]
                  : null),
      maxLines: maxLines,
      minLines: minLines,
      enabled: enabled,
      readOnly: readOnly,
      autofocus: autofocus,
      inputFormatters: inputFormatters,
      // RTL-native for Urdu: shaping, cursor and selection follow
      // RTL rules regardless of the ambient directionality. Latin
      // data (email/phone/numbers) edits LTR instead — forcing RTL
      // on it reordered cursor movement and punctuation.
      textDirection: latin ? TextDirection.ltr : TextDirection.rtl,
      textAlign: latin ? TextAlign.left : TextAlign.right,
      // Pin the colour (sweep W3 E2): AppTypography styles are
      // colour-null and otherwise inherit whatever ambient style a
      // host screen set; disabled must grey explicitly because an
      // explicit colour overrides the framework's disabled dimming.
      style: AppTypography.bodyLarge.copyWith(
        color: enabled
            ? Theme.of(context).colorScheme.onSurface
            : Theme.of(context).disabledColor,
      ),
      decoration: m360FieldDecoration(
        context,
        label: label,
        hint: hint,
        prefixIcon: prefixIconWidget ??
            (prefixIcon == null ? null : Icon(prefixIcon, size: 22)),
        suffixIcon: suffixIconWidget ??
            (suffixIcon == null ? null : Icon(suffixIcon, size: 22)),
      ).copyWith(errorText: errorText, counterText: ''),
    );
  }
}

/// Shared field decoration for every design-system field ([M360TextField],
/// [M360Dropdown], [M360DatePicker]).
///
/// Nastaleeq label + hint + error text, radius 12, teal focus ring.
/// Fields must never build their own [InputDecoration].
///
/// Takes [context] (phase 7): border, fill and hint colours come from
/// the current theme so fields render correctly in light and dark mode.
InputDecoration m360FieldDecoration(
  BuildContext context, {
  required String label,
  String? hint,
  Widget? prefixIcon,
  Widget? suffixIcon,
}) {
  return InputDecoration(
    labelText: label,
    labelStyle: AppTypography.labelCentered.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    ),
    floatingLabelStyle: AppTypography.labelCentered.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    ),
    hintText: hint,
    // Policy: hints MUST be Nastaleeq.
    hintStyle: AppTypography.labelCentered.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    ),
    hintTextDirection: TextDirection.rtl,
    floatingLabelBehavior: FloatingLabelBehavior.auto,
    prefixIcon: prefixIcon,
    suffixIcon: suffixIcon,
    prefixIconColor: Theme.of(context).colorScheme.onSurfaceVariant,
    suffixIconColor: Theme.of(context).colorScheme.onSurfaceVariant,
    filled: true,
    fillColor: Theme.of(context).colorScheme.surface,
    contentPadding: const EdgeInsets.symmetric(
      horizontal: M360Spacing.md,
      vertical: M360Spacing.md,
    ),
    // Phase 10: boundaries come from colorScheme.outline — light is
    // the divider grey (unchanged), dark is darkOutline (4.04:1;
    // dividerColor was 1.39:1, fields had no visible edge in dark).
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(M360Radius.md),
      borderSide: BorderSide(color: Theme.of(context).colorScheme.outline),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(M360Radius.md),
      borderSide: BorderSide(color: Theme.of(context).colorScheme.outline),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(M360Radius.md),
      borderSide: BorderSide(color: context.fg(AppColors.primary), width: 2),
    ),
    errorBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(M360Radius.md),
      borderSide: BorderSide(color: context.fg(AppColors.error)),
    ),
    focusedErrorBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(M360Radius.md),
      borderSide: BorderSide(color: context.fg(AppColors.error), width: 2),
    ),
    disabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(M360Radius.md),
      borderSide: BorderSide(
          color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.6)),
    ),
    errorStyle: AppTypography.bodySmall.copyWith(
      color: context.fg(AppColors.error),
    ),
    errorMaxLines: 3,
  );
}

///
/// Renders an [M360TextField] in read-only mode with a trailing affordance
/// icon; [onTap] opens the picker and the caller writes the chosen value
/// into [controller].
class M360PickerField extends StatelessWidget {
  /// Creates a picker-backed field.
  const M360PickerField({
    super.key,
    required this.label,
    required this.controller,
    required this.onTap,
    this.hint,
    this.validator,
    this.pickerIcon = Icons.calendar_today,
    this.enabled = true,
  });

  /// Urdu label (Nastaleeq).
  final String label;

  /// Controller holding the display value.
  final TextEditingController controller;

  /// Opens the picker.
  final VoidCallback onTap;

  /// Urdu hint (Nastaleeq).
  final String? hint;

  /// Validation.
  final FormFieldValidator<String>? validator;

  /// Trailing affordance icon.
  final IconData pickerIcon;

  /// Disabled state.
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return M360TextField(
      label: label,
      hint: hint,
      controller: controller,
      validator: validator,
      readOnly: true,
      enabled: enabled,
      suffixIcon: pickerIcon,
      onTap: enabled ? onTap : null,
    );
  }
}
