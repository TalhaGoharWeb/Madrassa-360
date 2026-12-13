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
