/// شرائط داخلہ و ہدایات — admission rules (phase 14d).
///
/// The rules page printed with the admission form. Every madrasa
/// edits its own text (`tenant_settings.admission_rules`, migration
/// 071; member read / tenant-admin write under the existing RLS).
/// When a tenant has not customised it, [kDefaultAdmissionRules] —
/// original wording in simple Urdu, modelled on the structure of
/// the real forms the owner supplied (Wifaq / academy / jamia
/// templates), never copied from them — is printed instead.
///
/// One rule per line. Leading numbering/bullets typed by the admin
/// are stripped at print time and replaced with clean numbering.
library;

/// Default sharait, one rule per line, simple Urdu.
const String kDefaultAdmissionRules = '''
داخلہ فارم مکمل اور درست کوائف کے ساتھ پُر کر کے دفتر میں جمع کرائیں۔
داخلے کے وقت ب فارم کی نقل، والد کے شناختی کارڈ کی نقل اور سابقہ ادارے کا سرٹیفکیٹ (اگر ہو) ساتھ لائیں۔
طالب علم کی تاریخ پیدائش ب فارم کے مطابق درج کی جائے گی، بعد میں تبدیلی نہیں ہوگی۔
داخلہ فیس اور ماہانہ فیس مقررہ تاریخ تک ادا کرنا والدین/سرپرست کی ذمہ داری ہے۔
طالب علم مدرسے کے اوقات کی پابندی کرے گا اور بغیر اطلاع غیر حاضر نہیں رہے گا۔
رخصت کی ضرورت ہو تو پہلے سے تحریری درخواست دی جائے، ہنگامی صورت میں فون پر اطلاع دیں۔
مدرسے کے قواعد و ضوابط، اساتذہ اور ساتھی طلبہ کے احترام کی مکمل پابندی لازم ہے۔
موبائل فون اور دیگر قیمتی اشیاء مدرسے لانا منع ہے، گم ہونے کی صورت میں ادارہ ذمہ دار نہیں ہوگا۔
طالب علم کی تعلیمی کارکردگی اور حاضری کی اطلاع وقتاً فوقتاً والدین/سرپرست کو دی جائے گی۔
پتہ یا رابطہ نمبر تبدیل ہو تو فوراً دفتر کو اطلاع دیں۔
مدرسہ چھوڑنے کی صورت میں ایک ماہ پہلے اطلاع دیں اور تمام واجبات ادا کر کے سرٹیفکیٹ حاصل کریں۔
قواعد کی خلاف ورزی پر انتظامیہ داخلہ منسوخ کرنے کا حق محفوظ رکھتی ہے۔
''';

/// Splits stored rules text into clean rule lines: blank lines
/// dropped, leading numbering (`1.` / `۱۔` / `-` / `•`) stripped so
/// the printer can number uniformly. Falls back to the default
/// rules when [raw] is null/blank.
List<String> admissionRuleLines(String? raw) {
  final source =
      (raw == null || raw.trim().isEmpty) ? kDefaultAdmissionRules : raw;
  final lines = <String>[];
  for (final line in source.split('\n')) {
    var s = line.trim();
    if (s.isEmpty) continue;
    s = s
        .replaceFirst(
          RegExp(r'^[0-9۰-۹٠-٩]+[\.\)\۔\-:]\s*'),
          '',
        )
        .replaceFirst(RegExp(r'^[-•*]\s*'), '')
        .trim();
    if (s.isNotEmpty) lines.add(s);
  }
  return lines.isEmpty ? admissionRuleLines(kDefaultAdmissionRules) : lines;
}

/// Urdu-Indic numeral for rule numbering (۱، ۲، ۳ …).
String urduNumeral(int n) {
  const digits = ['۰', '۱', '۲', '۳', '۴', '۵', '۶', '۷', '۸', '۹'];
  return n.toString().split('').map((c) {
    final d = int.tryParse(c);
    return d == null ? c : digits[d];
  }).join();
}
