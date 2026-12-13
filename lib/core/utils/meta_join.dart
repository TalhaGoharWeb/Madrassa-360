/// مدرسہ 360 — میٹا لائن جوڑ
/// Composite meta-line joining (phase 11).
///
/// Tile meta lines join parts with a bullet: «احمد علی • نقد». When a
/// part is missing (no linked student, no class, no city) the old
/// string interpolation left the separator dangling — «— • نقد»
/// rendered with the dash and bullet scrambled at the line start,
/// «- ستمبر 2026» led with a dash, «• 3 ماہ بقایا» led with a bullet
/// (user screenshots, 2026-12-12). [joinMeta] omits null, empty and
/// dash-placeholder parts so the line always reads as whole facts
/// separated by bullets, in RTL order.
///
/// Bidi (UI medium audit): a part containing Latin/digits (phone,
/// email, roll number) is wrapped in LRI…PDI isolates so it cannot
/// reorder neighbouring Urdu parts or the bullet separators.
library;

/// Joins the non-empty [parts] with [separator] (bullet by default).
///
/// A part that is null, blank, or the lone dash placeholder «—»
/// (the view-layer fallback for a missing name/number) is omitted.
/// Returns '' when nothing remains — callers that must show
/// something supply their own fallback.
String joinMeta(Iterable<String?> parts, {String separator = ' • '}) {
  return parts
      .map((p) => p?.trim() ?? '')
      .where((p) => p.isNotEmpty && p != '—')
      .map(_isolateLatinPart)
      .join(separator);
}

String _isolateLatinPart(String value) {
  final hasLatinOrDigit = value.codeUnits.any(
    (c) => (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x7A),
  );
  // Only isolate parts that are predominantly Latin data (email,
  // phone, code); an Urdu part with an embedded year/number keeps
  // its natural RTL flow.
  final hasUrdu = value.codeUnits.any((c) => c >= 0x0600 && c <= 0x06FF);
  if (!hasLatinOrDigit || hasUrdu) return value;
  return '\u2066$value\u2069';
}
