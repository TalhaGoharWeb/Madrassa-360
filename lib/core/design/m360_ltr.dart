import 'package:flutter/material.dart';

import 'package:madrasa_360/core/constants/app_typography.dart';

/// مدرسہ 360 — لاطینی متن
/// Technical text (emails, invoice numbers, ISBNs, URLs) inside RTL pages.
///
/// [M360LatinText] forces LTR base direction and Nastaleeq rendering
/// so mixed content stays legible; [M360Email] is a semantic alias for
/// emails/contact text.
///
/// Bidi protection (UI medium audit): the text is wrapped in Unicode
/// directional isolates (LRI U+2066 … PDI U+2069) so an email/phone/
/// URL embedded in an Urdu line cannot reorder the surrounding Urdu
/// punctuation, and trailing digits of a phone number cannot jump to
/// the wrong end. Isolates are zero-width; the visible glyphs are
/// unchanged. [isolateLatin] exposes the same wrapping for mixed
/// strings built with joinMeta/interpolation.

class M360LatinText extends StatelessWidget {
  /// Creates LTR technical text.
  const M360LatinText(
    this.text, {
    super.key,
    this.style,
    this.textAlign,
    this.maxLines,
    this.overflow,
  });

  /// The technical text (email, identifier, URL, number).
  final String text;

  /// Style override; defaults to [AppTypography.bodyMedium].
  final TextStyle? style;

  /// Horizontal alignment.
  final TextAlign? textAlign;

  /// Max lines before ellipsizing.
  final int? maxLines;

  /// Overflow behavior.
  final TextOverflow? overflow;

  @override
  Widget build(BuildContext context) {
    return Text(
      isolateLatin(text),
      textDirection: TextDirection.ltr,
      style: style ?? AppTypography.bodyMedium,
      textAlign: textAlign,
      maxLines: maxLines,
      overflow: overflow,
    );
  }
}

/// Semantic alias for emails/contact text in RTL layouts.
class M360Email extends M360LatinText {
  /// Creates LTR email text.
  const M360Email(
    super.text, {
    super.key,
    super.style,
    super.textAlign,
    super.maxLines,
    super.overflow,
  });
}

/// Wraps [value] in LRI…PDI directional isolates when it contains
/// Latin/digit content, so it renders as one LTR unit inside RTL
/// text. Pure-Urdu strings are returned unchanged.
String isolateLatin(String value) {
  if (value.isEmpty) return value;
  final hasLatinOrDigit = value.codeUnits.any(
    (c) => (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x7A),
  );
  if (!hasLatinOrDigit) return value;
  return '\u2066$value\u2069';
}

/// Single-line text that shrinks to fit — but never below a legible
/// floor (Wave H3 truncation audit).
///
/// Bare `FittedBox(scaleDown)` shrinks without limit: at 360dp with
/// text scale 2.0 a long Nastaleeq title/stat value collapsed to a
/// few effective sp, below the 15sp Nastaleeq floor
/// (REG-P3-003) and far below the size the user chose. This widget
/// measures the natural width, allows at most [minScale] shrink
/// (and never below [minEffectiveFontSize] effective sp); past that
/// it renders at the floor size with an ellipsis instead — a
/// readable truncated label beats an unreadable complete one, and
/// the full text stays available to semantics via the caller's
/// label/tooltip where one exists.
class M360ScaleDownText extends StatelessWidget {
  /// Creates floor-bounded scale-down text.
  const M360ScaleDownText(
    this.text, {
    super.key,
    this.style,
    this.textDirection = TextDirection.rtl,
    this.alignment = AlignmentDirectional.centerStart,
    this.minScale = 0.75,
    this.minEffectiveFontSize = 15,
  });

  /// The single-line label.
  final String text;

  /// Style; defaults to the ambient [DefaultTextStyle].
  final TextStyle? style;

  /// Base direction (Urdu labels stay RTL).
  final TextDirection textDirection;

  /// Alignment inside the available width.
  final AlignmentDirectional alignment;

  /// Most shrink allowed relative to the natural (scaled) size.
  final double minScale;

  /// Effective-size floor in sp after text scaling + shrink.
  final double minEffectiveFontSize;

  @override
  Widget build(BuildContext context) {
    final effectiveStyle = DefaultTextStyle.of(context).style.merge(style);
    final scaler = MediaQuery.textScalerOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        if (!constraints.hasBoundedWidth) {
          return Text(
            text,
            style: effectiveStyle,
            textDirection: textDirection,
            maxLines: 1,
            softWrap: false,
          );
        }
        final painter = TextPainter(
          text: TextSpan(text: text, style: effectiveStyle),
          textDirection: textDirection,
          textScaler: scaler,
          maxLines: 1,
        )..layout();
        final natural = painter.width;
        final avail = constraints.maxWidth;
        if (natural <= avail || natural == 0) {
          return Align(
            alignment: alignment,
            child: Text(
              text,
              style: effectiveStyle,
              textDirection: textDirection,
              maxLines: 1,
              softWrap: false,
            ),
          );
        }
        final fitScale = avail / natural;
        final fontSize = effectiveStyle.fontSize ?? 15;
        final effectiveAtFit = scaler.scale(fontSize) * fitScale;
        if (fitScale >= minScale && effectiveAtFit >= minEffectiveFontSize) {
          return FittedBox(
            fit: BoxFit.scaleDown,
            alignment: alignment,
            child: Text(
              text,
              style: effectiveStyle,
              textDirection: textDirection,
              maxLines: 1,
              softWrap: false,
            ),
          );
        }
        // Below the floor: render at the largest size that still
        // respects both bounds and ellipsize honestly.
        final floorScale =
            minScale > minEffectiveFontSize / scaler.scale(fontSize)
                ? minScale
                : minEffectiveFontSize / scaler.scale(fontSize);
        final floorFontSize = fontSize * floorScale.clamp(0.1, 1.0);
        return Align(
          alignment: alignment,
          child: Text(
            text,
            style: effectiveStyle.copyWith(fontSize: floorFontSize),
            textDirection: textDirection,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
          ),
        );
      },
    );
  }
}
