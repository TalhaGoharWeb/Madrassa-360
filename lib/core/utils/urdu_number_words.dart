/// اردو عددی الفاظ
/// Urdu number-to-words converter (for dates on certificates, e.g.
/// تاریخ پیدائش حروف میں: پندرہ جنوری دو ہزار پندرہ).
///
/// Pure functions, no dependencies. Supports 0–99,999,999 (lakh/crore
/// system as used in Urdu). Negative or out-of-range input returns
/// null so callers can leave the field blank instead of printing a
/// wrong value on an official document.

const _ones = [
  'صفر',
  'ایک',
  'دو',
  'تین',
  'چار',
  'پانچ',
  'چھ',
  'سات',
  'آٹھ',
  'نو',
  'دس',
  'گیارہ',
  'بارہ',
  'تیرہ',
  'چودہ',
  'پندرہ',
  'سولہ',
  'سترہ',
  'اٹھارہ',
  'انیس',
  'بیس',
  'اکیس',
  'بائیس',
  'تیئیس',
  'چوبیس',
  'پچیس',
  'چھبیس',
  'ستائیس',
  'اٹھائیس',
  'انتیس',
  'تیس',
  'اکتیس',
  'بتیس',
  'تینتیس',
  'چونتیس',
  'پینتیس',
  'چھتیس',
  'سینتیس',
  'اڑتیس',
  'انتالیس',
  'چالیس',
  'اکتالیس',
  'بیالیس',
  'تینتالیس',
  'چوالیس',
  'پینتالیس',
  'چھیالیس',
  'سینتالیس',
  'اڑتالیس',
  'انچاس',
  'پچاس',
  'اکاون',
  'باون',
  'ترپن',
  'چون',
  'پچپن',
  'چھپن',
  'ستاون',
  'اٹھاون',
  'انسٹھ',
  'ساٹھ',
  'اکسٹھ',
  'باسٹھ',
  'تریسٹھ',
  'چونسٹھ',
  'پینسٹھ',
  'چھیاسٹھ',
  'سڑسٹھ',
  'اڑسٹھ',
  'انہتر',
  'ستر',
  'اکہتر',
  'بہتر',
  'تہتر',
  'چوہتر',
  'پچھتر',
  'چھہتر',
  'ستتر',
  'اٹھہتر',
  'اناسی',
  'اسی',
  'اکاسی',
  'بیاسی',
  'تراسی',
  'چوراسی',
  'پچاسی',
  'چھیاسی',
  'ستاسی',
  'اٹھاسی',
  'نواسی',
  'نوے',
  'اکانوے',
  'بانوے',
  'ترانوے',
  'چورانوے',
  'پچانوے',
  'چھیانوے',
  'ستانوے',
  'اٹھانوے',
  'ننانوے',
];

/// Urdu words for [n] (0–99,999,999), or null when out of range.
String? urduNumberWords(int n) {
  if (n < 0 || n > 99999999) return null;
  if (n < 100) return _ones[n];
  final parts = <String>[];
  var rest = n;
  final crore = rest ~/ 10000000;
  if (crore > 0) {
    parts.add('${_ones[crore]} کروڑ');
    rest %= 10000000;
  }
  final lakh = rest ~/ 100000;
  if (lakh > 0) {
    parts.add('${_ones[lakh]} لاکھ');
    rest %= 100000;
  }
  final thousand = rest ~/ 1000;
  if (thousand > 0) {
    parts.add('${_ones[thousand]} ہزار');
    rest %= 1000;
  }
  final hundred = rest ~/ 100;
  if (hundred > 0) {
    parts.add('${_ones[hundred]} سو');
    rest %= 100;
  }
  if (rest > 0) parts.add(_ones[rest]);
  return parts.join(' ');
}

const urduMonthNames = [
  'جنوری',
  'فروری',
  'مارچ',
  'اپریل',
  'مئی',
  'جون',
  'جولائی',
  'اگست',
  'ستمبر',
  'اکتوبر',
  'نومبر',
  'دسمبر',
];

/// A date in Urdu words: «پندرہ جنوری دو ہزار پندرہ».
/// Null when [iso] is not a parseable YYYY-MM-DD date.
String? urduDateWords(String? iso) {
  final d = parseIsoDate(iso);
  if (d == null) return null;
  final day = urduNumberWords(d.day);
  final year = urduNumberWords(d.year);
  if (day == null || year == null) return null;
  return '$day ${urduMonthNames[d.month - 1]} $year';
}

/// Strict YYYY-MM-DD parse (rejects impossible dates like 2026-02-30,
/// which [DateTime] would silently roll over).
DateTime? parseIsoDate(String? iso) {
  if (iso == null) return null;
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(iso.trim());
  if (m == null) return null;
  final y = int.parse(m.group(1)!);
  final mo = int.parse(m.group(2)!);
  final d = int.parse(m.group(3)!);
  if (mo < 1 || mo > 12 || d < 1 || d > 31) return null;
  final dt = DateTime(y, mo, d);
  if (dt.year != y || dt.month != mo || dt.day != d) return null;
  return dt;
}

/// «13 دسمبر 2026» — day/month-name/year for certificate fields.
/// Returns the raw [iso] unchanged when unparseable (never invents).
String? urduDateShort(String? iso) {
  final d = parseIsoDate(iso);
  if (d == null) return iso;
  return '${d.day} ${urduMonthNames[d.month - 1]} ${d.year}';
}
