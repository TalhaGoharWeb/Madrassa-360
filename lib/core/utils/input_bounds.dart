/// ان پٹ حدود — client-side input bounds (deep audit 2026-12-13,
/// SEC Low). The server enforces the same bounds (migration 085:
/// NOT VALID CHECKs + date guard triggers); these helpers give the
/// user an honest Urdu message BEFORE the round-trip instead of a
/// raw constraint error after it. Bounds are generous — they catch
/// typos (extra zeros, month 2026-13, future-dated payments), not
/// legitimate madrasa amounts.
library;

/// Largest single amount the app accepts, in rupees (100 crore).
/// Mirrors the 085 CHECK cap.
const int kMaxAmountRupees = 1000000000;

/// How far back a certificate issue date may be (085 mint guard).
const int kCertMaxBackdateDays = 730;

final _monthRe = RegExp(r'^\d{4}-(0[1-9]|1[0-2])$');

/// True for a real 'YYYY-MM' month — '2026-13' is not a month.
bool isValidMonthKey(String month) => _monthRe.hasMatch(month.trim());

/// Urdu error for an amount field, or null when acceptable.
/// [allowZero] for fields where 0 is a real value (discounts).
String? amountBoundError(num? rupees, {bool allowZero = false}) {
  if (rupees == null || rupees.isNaN || rupees.isInfinite) {
    return 'درست رقم لکھیں';
  }
  if (allowZero ? rupees < 0 : rupees <= 0) {
    return allowZero ? 'رقم منفی نہیں ہو سکتی' : 'رقم صفر سے زیادہ ہونی چاہیے';
  }
  if (rupees > kMaxAmountRupees) {
    return 'رقم بہت بڑی ہے — ہندسے دوبارہ چیک کریں';
  }
  return null;
}

/// Urdu error when [date] is in the future (payments, attendance,
/// donations are records of things that already happened). One day
/// of slack absorbs timezone/clock differences, matching 085.
String? futureDateError(DateTime date, {DateTime? today}) {
  final now = today ?? DateTime.now();
  final limit = DateTime(now.year, now.month, now.day + 1);
  final d = DateTime(date.year, date.month, date.day);
  return d.isAfter(limit) ? 'آئندہ کی تاریخ نہیں لکھی جا سکتی' : null;
}

/// Urdu error for a certificate issue date: never future, never
/// backdated beyond [kCertMaxBackdateDays] (a serial minted today
/// must not pose as issued years ago).
String? certIssueDateError(DateTime date, {DateTime? today}) {
  final future = futureDateError(date, today: today);
  if (future != null) return future;
  final now = today ?? DateTime.now();
  final earliest = DateTime(now.year, now.month, now.day)
      .subtract(const Duration(days: kCertMaxBackdateDays));
  final d = DateTime(date.year, date.month, date.day);
  return d.isBefore(earliest)
      ? 'اجراء کی تاریخ دو سال سے پرانی نہیں ہو سکتی'
      : null;
}
