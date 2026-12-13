/// مشترکہ خرابی پیغام — shared module error mapper (CODE-M4,
/// deep audit 2026-12-13).
///
/// The 15b–15d modules each copy-pasted a string-matching mapper
/// (`hostelErrorUrdu`, `transportErrorUrdu`, … in the repositories)
/// and none of them logged: a field failure left no trace anywhere.
/// This is the one mapper screens call now:
///
/// * the raw error is logged through [AppLogger] (redacting) with a
///   [tag] naming the module/action — failures leave a trace;
/// * module-specific server messages are supplied by the caller as
///   [domainMessages] (substring → Urdu), so the honest, specific
///   wording each module already had is preserved verbatim;
/// * the shared shapes (permission/RLS, foreign-key, unique,
///   network, session) map once, here;
/// * anything else gets the generic honest Urdu fallback — never a
///   raw exception string.
library;

import '../observability/app_logger.dart';

/// Maps [error] to a user-safe Urdu message and logs the raw error.
///
/// [tag] identifies the failure site in logs, e.g. `'hostel/saveRoom'`.
/// [domainMessages] maps server-message substrings to specific Urdu
/// explanations, checked in iteration order before the shared shapes.
/// [permissionMessage] overrides the shared permission wording when a
/// module names its own permission (e.g. «کینٹین کے انتظام کی اجازت
/// نہیں ہے»). [fallbackMessage] overrides the generic fallback when
/// a screen's honest wording names the action that failed.
String sharedModuleErrorUrdu(
  Object error, {
  required String tag,
  Map<String, String> domainMessages = const {},
  String? permissionMessage,
  String? fallbackMessage,
  StackTrace? stackTrace,
}) {
  AppLogger().warning('$tag failed', error: error, stackTrace: stackTrace);
  final s = error.toString();
  for (final entry in domainMessages.entries) {
    if (s.contains(entry.key)) return entry.value;
  }
  if (s.contains('42501') ||
      s.contains('permission') ||
      s.contains('row-level security') ||
      (s.contains('missing ') && s.contains('.'))) {
    return permissionMessage ?? 'اس کی اجازت نہیں ہے';
  }
  if (s.contains('23503') || s.contains('foreign key')) {
    return 'یہ ریکارڈ کسی اور جگہ استعمال ہو رہا ہے، حذف نہیں ہو سکتا';
  }
  if (s.contains('23505') || s.contains('duplicate key')) {
    return 'یہ ریکارڈ پہلے سے موجود ہے';
  }
  if (s.contains('SocketException') ||
      s.contains('Failed host lookup') ||
      s.contains('TimeoutException') ||
      s.contains('timed out') ||
      s.contains('Connection refused') ||
      s.contains('Network is unreachable')) {
    return 'انٹرنیٹ نہیں مل رہا — کنکشن چیک کر کے دوبارہ کوشش کریں';
  }
  if (s.contains('JWT') || (s.contains('session') && s.contains('expired'))) {
    return 'نشست ختم ہو گئی ہے — دوبارہ داخل ہوں';
  }
  return fallbackMessage ??
      'محفوظ نہیں ہو سکا — انٹرنیٹ چیک کر کے دوبارہ کوشش کریں';
}
