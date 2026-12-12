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
      .join(separator);
}
