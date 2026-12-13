/// درآمدی خانے — import field definitions + header auto-detection
/// (Phase 13d).
///
/// Each importable field carries the header spellings madrasas
/// actually use in registers/Excel — English and Urdu — so the
/// mapping step starts pre-filled and the user only corrects it.
/// Matching is forgiving (case, spaces, underscores, punctuation)
/// but never guesses between two fields: a column maps to at most
/// one field and a field to at most one column.
library;

/// Which register is being imported.
enum ImportKind { students, staff }

/// One importable field.
class ImportField {
  const ImportField({
    required this.key,
    required this.labelUrdu,
    required this.required,
    required this.aliases,
    this.hintUrdu,
  });

  /// Stable key used in row maps (`name`, `father_name`, …).
  final String key;

  /// Urdu label shown in the mapping step.
  final String labelUrdu;

  /// True when a row without this value cannot be imported (mirrors
  /// the manual form's required fields).
  final bool required;

  /// Header spellings that auto-map to this field (EN + Urdu).
  final List<String> aliases;

  /// Optional one-line guidance under the mapping dropdown.
  final String? hintUrdu;
}

/// Student fields — required set mirrors the admission dialog
/// (name, father name, darja). Class is required in effect but can
/// also come from the screen's default-darja picker, so it is not
/// marked [ImportField.required] here; row validation enforces it.
const List<ImportField> kStudentImportFields = [
  ImportField(
    key: 'name',
    labelUrdu: 'طالب علم کا نام',
    required: true,
    aliases: [
      'name',
      'student name',
      'student',
      'نام',
      'طالب علم کا نام',
      'طالب علم',
      'نام طالب علم',
    ],
  ),
  ImportField(
    key: 'father_name',
    labelUrdu: 'والد کا نام',
    required: true,
    aliases: [
      'father name',
      'father',
      'parent name',
      'والد کا نام',
      'والد',
    ],
  ),
  ImportField(
    key: 'class',
    labelUrdu: 'جماعت / درجہ',
    required: false,
    hintUrdu: 'فائل کی جماعت مدرسے کے درجات سے ملائی جائے گی',
    aliases: [
      'class',
      'darja',
      'grade',
      'class name',
      'جماعت',
      'درجہ',
      'کلاس',
    ],
  ),
  ImportField(
    key: 'section',
    labelUrdu: 'سیکشن',
    required: false,
    aliases: ['section', 'سیکشن', 'شعبہ جماعت'],
  ),
  ImportField(
    key: 'roll_no',
    labelUrdu: 'رول نمبر',
    required: false,
    hintUrdu: 'خالی چھوڑیں تو نیا رول نمبر خود بنے گا',
    aliases: [
      'roll no',
      'roll number',
      'roll',
      'admission no',
      'رول نمبر',
      'رول',
      'داخلہ نمبر',
    ],
  ),
  ImportField(
    key: 'phone',
    labelUrdu: 'والد کا فون نمبر',
    required: false,
    aliases: [
      'phone',
      'mobile',
      'contact',
      'guardian phone',
      'father phone',
      'فون',
      'فون نمبر',
      'موبائل',
      'رابطہ نمبر',
      'والد کا فون',
    ],
  ),
  ImportField(
    key: 'date_of_birth',
    labelUrdu: 'تاریخ پیدائش',
    required: false,
    aliases: [
      'date of birth',
      'dob',
      'birth date',
      'تاریخ پیدائش',
      'پیدائش',
    ],
  ),
  ImportField(
    key: 'date_of_admit',
    labelUrdu: 'تاریخ داخلہ',
    required: false,
    aliases: [
      'date of admission',
      'admission date',
      'admit date',
      'تاریخ داخلہ',
      'داخلہ تاریخ',
    ],
  ),
  ImportField(
    key: 'address',
    labelUrdu: 'پتہ',
    required: false,
    aliases: ['address', 'پتہ', 'رہائش'],
  ),
  // ── Phase 14d admission fields (all optional) ─────────────────
  ImportField(
    key: 'b_form_no',
    labelUrdu: 'ب فارم نمبر',
    required: false,
    aliases: [
      'b form',
      'bform',
      'b form no',
      'bay form',
      'child registration',
      'ب فارم',
      'ب فارم نمبر',
      'فارم ب',
    ],
  ),
  ImportField(
    key: 'father_cnic',
    labelUrdu: 'والد کا شناختی کارڈ نمبر',
    required: false,
    aliases: [
      'father cnic',
      'father nic',
      'cnic',
      'nic',
      'والد کا شناختی کارڈ',
      'والد شناختی کارڈ',
      'شناختی کارڈ نمبر',
      'شناختی کارڈ',
    ],
  ),
  ImportField(
    key: 'mother_name',
    labelUrdu: 'والدہ کا نام',
    required: false,
    aliases: ['mother name', 'mother', 'والدہ کا نام', 'والدہ'],
  ),
  ImportField(
    key: 'mother_cnic',
    labelUrdu: 'والدہ کا شناختی کارڈ نمبر',
    required: false,
    aliases: [
      'mother cnic',
      'mother nic',
      'والدہ کا شناختی کارڈ',
      'والدہ شناختی کارڈ',
    ],
  ),
  ImportField(
    key: 'father_occupation',
    labelUrdu: 'والد کا پیشہ',
    required: false,
    aliases: [
      'father occupation',
      'occupation',
      'profession',
      'والد کا پیشہ',
      'پیشہ',
    ],
  ),
  ImportField(
    key: 'guardian_name',
    labelUrdu: 'سرپرست کا نام',
    required: false,
    aliases: [
      'guardian name',
      'guardian',
      'سرپرست کا نام',
      'سرپرست',
    ],
  ),
  ImportField(
    key: 'guardian_relation',
    labelUrdu: 'سرپرست کا رشتہ',
    required: false,
    aliases: [
      'guardian relation',
      'relation',
      'relationship',
      'سرپرست کا رشتہ',
      'رشتہ',
    ],
  ),
  ImportField(
    key: 'guardian_cnic',
    labelUrdu: 'سرپرست کا شناختی کارڈ نمبر',
    required: false,
    aliases: [
      'guardian cnic',
      'guardian nic',
      'سرپرست کا شناختی کارڈ',
      'سرپرست شناختی کارڈ',
    ],
  ),
  ImportField(
    key: 'present_address',
    labelUrdu: 'موجودہ پتہ',
    required: false,
    aliases: [
      'present address',
      'current address',
      'موجودہ پتہ',
      'حالیہ پتہ',
    ],
  ),
  ImportField(
    key: 'permanent_address',
    labelUrdu: 'مستقل پتہ',
    required: false,
    aliases: ['permanent address', 'مستقل پتہ', 'آبائی پتہ'],
  ),
  ImportField(
    key: 'district',
    labelUrdu: 'ضلع',
    required: false,
    aliases: ['district', 'ضلع'],
  ),
  ImportField(
    key: 'whatsapp_no',
    labelUrdu: 'واٹس ایپ نمبر',
    required: false,
    aliases: [
      'whatsapp',
      'whatsapp no',
      'whatsapp number',
      'واٹس ایپ',
      'واٹس ایپ نمبر',
    ],
  ),
  ImportField(
    key: 'previous_education',
    labelUrdu: 'سابقہ تعلیم',
    required: false,
    aliases: [
      'previous education',
      'previous class',
      'سابقہ تعلیم',
      'پچھلی تعلیم',
    ],
  ),
  ImportField(
    key: 'previous_institution',
    labelUrdu: 'سابقہ مدرسہ/ادارہ',
    required: false,
    aliases: [
      'previous institution',
      'previous madrasa',
      'previous school',
      'سابقہ مدرسہ',
      'سابقہ ادارہ',
      'سابقہ اسکول',
    ],
  ),
  ImportField(
    key: 'previous_duration',
    labelUrdu: 'سابقہ عرصہ تعلیم',
    required: false,
    aliases: [
      'previous duration',
      'duration',
      'سابقہ عرصہ',
      'عرصہ تعلیم',
      'عرصہ',
    ],
  ),
  ImportField(
    key: 'desired_class',
    labelUrdu: 'مطلوبہ درجہ/جماعت',
    required: false,
    aliases: [
      'desired class',
      'class sought',
      'مطلوبہ درجہ',
      'مطلوبہ جماعت',
      'درجہ مطلوب',
    ],
  ),
  ImportField(
    key: 'family_no',
    labelUrdu: 'خاندان نمبر',
    required: false,
    aliases: ['family no', 'family number', 'خاندان نمبر', 'خاندان'],
  ),
  ImportField(
    key: 'admission_fee',
    labelUrdu: 'داخلہ فیس (روپے)',
    required: false,
    aliases: ['admission fee', 'داخلہ فیس'],
  ),
  ImportField(
    key: 'monthly_fee',
    labelUrdu: 'ماہانہ فیس (روپے)',
    required: false,
    aliases: ['monthly fee', 'fee', 'ماہانہ فیس', 'فیس'],
  ),
];

/// Staff fields — required set mirrors the staff form (name, father
/// name, designation, phone, salary).
const List<ImportField> kStaffImportFields = [
  ImportField(
    key: 'name',
    labelUrdu: 'نام',
    required: true,
    aliases: ['name', 'staff name', 'employee name', 'نام', 'ملازم کا نام'],
  ),
  ImportField(
    key: 'father_name',
    labelUrdu: 'والد کا نام',
    required: true,
    aliases: ['father name', 'father', 'والد کا نام', 'والد'],
  ),
  ImportField(
    key: 'designation',
    labelUrdu: 'عہدہ',
    required: true,
    aliases: [
      'designation',
      'role',
      'post',
      'job title',
      'عہدہ',
      'منصب',
      'ذمہ داری',
    ],
  ),
  ImportField(
    key: 'phone',
    labelUrdu: 'فون نمبر',
    required: true,
    aliases: [
      'phone',
      'mobile',
      'contact',
      'whatsapp',
      'فون',
      'فون نمبر',
      'موبائل',
      'رابطہ نمبر',
    ],
  ),
  ImportField(
    key: 'salary',
    labelUrdu: 'ماہانہ تنخواہ (روپے)',
    required: true,
    aliases: [
      'salary',
      'monthly salary',
      'pay',
      'تنخواہ',
      'ماہانہ تنخواہ',
      'مشاہرہ',
    ],
  ),
  ImportField(
    key: 'department',
    labelUrdu: 'شعبہ',
    required: false,
    hintUrdu: 'تعلیمی، انتظامیہ یا مالیات',
    aliases: ['department', 'dept', 'شعبہ'],
  ),
  ImportField(
    key: 'joining_date',
    labelUrdu: 'تاریخ شمولیت',
    required: false,
    aliases: [
      'joining date',
      'date of joining',
      'join date',
      'تاریخ شمولیت',
      'شمولیت',
    ],
  ),
  ImportField(
    key: 'cnic',
    labelUrdu: 'شناختی کارڈ نمبر',
    required: false,
    aliases: ['cnic', 'nic', 'id card', 'شناختی کارڈ', 'شناختی کارڈ نمبر'],
  ),
];

List<ImportField> importFieldsFor(ImportKind kind) =>
    kind == ImportKind.students ? kStudentImportFields : kStaffImportFields;

/// Normalises a header/alias for comparison: lowercase, Urdu digits
/// → ASCII, punctuation/underscores → space, collapsed whitespace.
String normalizeHeader(String raw) {
  var s = asciiDigits(raw.trim().toLowerCase());
  s = s.replaceAll(RegExp(r'[_\-./\\()\[\]{}:;،؛]+'), ' ');
  s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  return s;
}

/// Urdu/Arabic-Indic digits → ASCII (registers are often typed with
/// Urdu digits; numbers must still parse).
String asciiDigits(String raw) => raw.replaceAllMapped(
      RegExp(r'[۰-۹٠-٩]'),
      (m) {
        final c = m.group(0)!.codeUnitAt(0);
        return '${c >= 0x06F0 ? c - 0x06F0 : c - 0x0660}';
      },
    );

/// Auto-detects field → column index from [headers]. Exact alias
/// match wins; a header that merely *contains* an alias (e.g.
/// «Student Name (Urdu)») matches only if no exact match claimed the
/// field. Returns only detected fields.
Map<String, int> autoDetectMapping(
  List<ImportField> fields,
  List<String> headers,
) {
  final normalizedHeaders = [for (final h in headers) normalizeHeader(h)];
  final mapping = <String, int>{};
  final usedColumns = <int>{};

  // Pass 1: exact alias matches, in field order.
  for (final field in fields) {
    final aliases = field.aliases.map(normalizeHeader).toSet();
    for (var c = 0; c < headers.length; c++) {
      if (usedColumns.contains(c)) continue;
      if (aliases.contains(normalizedHeaders[c])) {
        mapping[field.key] = c;
        usedColumns.add(c);
        break;
      }
    }
  }
  // Pass 2: containment for fields still unmapped. Longer aliases
  // first so «والد کا نام» beats «نام» inside the same header.
  for (final field in fields) {
    if (mapping.containsKey(field.key)) continue;
    final aliases = field.aliases.map(normalizeHeader).toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    for (var c = 0; c < headers.length; c++) {
      if (usedColumns.contains(c) || normalizedHeaders[c].isEmpty) continue;
      if (aliases
          .any((a) => a.isNotEmpty && normalizedHeaders[c].contains(a))) {
        mapping[field.key] = c;
        usedColumns.add(c);
        break;
      }
    }
  }
  return mapping;
}

/// Parses a date cell to ISO `yyyy-MM-dd`, or null when unusable.
/// Accepts ISO, `dd/MM/yyyy`, `dd-MM-yyyy`, `dd.MM.yyyy` (Pakistani
/// register order is day-first) and Excel serials already converted
/// by the XLSX reader. Impossible dates (31/02) are rejected, never
/// rolled over silently.
String? parseImportDate(String raw) {
  final s = asciiDigits(raw.trim());
  if (s.isEmpty) return null;
  final iso = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})').firstMatch(s);
  if (iso != null) {
    return _validIso(
      int.parse(iso.group(1)!),
      int.parse(iso.group(2)!),
      int.parse(iso.group(3)!),
    );
  }
  final dmy =
      RegExp(r'^(\d{1,2})[/\-.](\d{1,2})[/\-.](\d{2,4})$').firstMatch(s);
  if (dmy != null) {
    var year = int.parse(dmy.group(3)!);
    if (year < 100) year += year >= 50 ? 1900 : 2000;
    return _validIso(year, int.parse(dmy.group(2)!), int.parse(dmy.group(1)!));
  }
  return null;
}

String? _validIso(int y, int m, int d) {
  if (y < 1900 || y > 2100 || m < 1 || m > 12 || d < 1 || d > 31) return null;
  final dt = DateTime.utc(y, m, d);
  if (dt.year != y || dt.month != m || dt.day != d) return null;
  return '${y.toString().padLeft(4, '0')}-'
      '${m.toString().padLeft(2, '0')}-'
      '${d.toString().padLeft(2, '0')}';
}

/// Parses a money cell (`30,000`, `Rs 30000`, `۳۰۰۰۰ روپے`) to a
/// double, or null. Negative/zero handling is the caller's rule.
double? parseImportMoney(String raw) {
  var s = asciiDigits(raw.trim());
  s = s
      .replaceAll(RegExp(r'(روپے|rs\.?|pkr)', caseSensitive: false), '')
      .replaceAll(',', '')
      .replaceAll('٬', '')
      .trim();
  if (s.isEmpty) return null;
  return double.tryParse(s);
}

/// Normalises a name for duplicate comparison: trimmed, collapsed
/// whitespace, case-folded. Urdu names compare as typed — no
/// transliteration guessing.
String normalizePersonName(String raw) =>
    raw.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
