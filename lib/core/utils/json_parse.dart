/// محفوظ JSON پڑھنا — defensive parsing for server rows.
///
/// PostgREST usually returns NUMERIC as a JSON number, but a column
/// type change, a view, or an RPC returning text can turn it into a
/// string; a hard cast (`as num`, `as String`) then throws and ONE
/// bad row kills the whole list load (deep audit 2026-12-13, CODE
/// Low). These helpers never throw: an unusable value becomes the
/// caller's fallback instead of an exception. Money converts to
/// integer paisa at this boundary — no double money past parsing.
library;

/// String value, or [fallback] when absent/not a string. Numbers
/// stringify (a roll_no stored as int still displays).
String jsonString(Object? v, [String fallback = '']) =>
    v is String ? v : (v is num ? '$v' : fallback);

String? jsonStringOrNull(Object? v) =>
    v is String ? v : (v is num ? '$v' : null);

/// Numeric value from a num or a numeric string, else null.
num? jsonNum(Object? v) {
  if (v is num) return v;
  if (v is String) return num.tryParse(v.trim());
  return null;
}

int jsonInt(Object? v, [int fallback = 0]) => jsonNum(v)?.round() ?? fallback;

double jsonDouble(Object? v, [double fallback = 0]) =>
    jsonNum(v)?.toDouble() ?? fallback;

/// Rupees (num or numeric string) → integer paisa.
int jsonPaisa(Object? v, [int fallback = 0]) {
  final n = jsonNum(v);
  return n == null ? fallback : (n * 100).round();
}

bool jsonBool(Object? v, [bool fallback = false]) {
  if (v is bool) return v;
  if (v is num) return v != 0;
  if (v is String) {
    final s = v.trim().toLowerCase();
    if (s == 'true' || s == 't' || s == '1') return true;
    if (s == 'false' || s == 'f' || s == '0') return false;
  }
  return fallback;
}

/// Date/datetime from an ISO string, else [fallback].
DateTime? jsonDate(Object? v, [DateTime? fallback]) =>
    v is String ? (DateTime.tryParse(v) ?? fallback) : fallback;
