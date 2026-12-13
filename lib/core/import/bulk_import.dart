/// درآمدی انجن — row preparation, validation and execution
/// (Phase 13d).
///
/// Preparation is pure: file rows + column mapping + reference data
/// (darjas, existing roll numbers / staff keys) in, drafts or Urdu
/// row errors out — so the screen can show an honest ready/problem
/// count before anything is written. Execution then saves row by
/// row through injected savers (the existing local-first
/// repositories, via their notifiers): a failed row is skipped with
/// its reason and never aborts the rest, cancel stops cleanly, and
/// the outcome reports imported / skipped / cancelled exactly as
/// they happened. Nothing here touches a database directly.
library;

import 'package:excel/excel.dart';
import 'package:uuid/uuid.dart';

import '../../data/models/custom_field.dart';
import '../../data/models/darja.dart';
import '../../data/models/staff.dart';
import '../../data/models/student.dart';
import '../../data/repositories/student_repository.dart'
    show DuplicateStudentException;
import '../utils/cnic_format.dart';
import 'import_fields.dart';
import 'tabular_file.dart';

/// One skipped row: where it is in the file and why, in Urdu.
class ImportRowError {
  const ImportRowError({
    required this.rowNumber,
    required this.reasonUrdu,
    this.name,
  });

  /// 1-based spreadsheet row number (header = 1).
  final int rowNumber;
  final String reasonUrdu;

  /// The person's name when the row had one (helps find the line).
  final String? name;

  String get line =>
      'قطار $rowNumber${name == null || name!.isEmpty ? '' : ' ($name)'}: '
      '$reasonUrdu';
}

/// Final, honest tally of an import run.
class ImportOutcome {
  const ImportOutcome({
    required this.totalRows,
    required this.imported,
    required this.skipped,
    required this.cancelled,
  });

  final int totalRows;
  final int imported;
  final List<ImportRowError> skipped;

  /// True when the user cancelled before every row was processed.
  /// Rows after the cancel point are neither imported nor skipped —
  /// [processed] says how far it got.
  final bool cancelled;

  int get processed => imported + skipped.length;
  int get notProcessed => totalRows - processed;
}

/// A prepared row: either a draft ready to save or an [error].
class PreparedRow<T> {
  const PreparedRow.ok(this.rowNumber, this.draft) : error = null;
  const PreparedRow.failed(this.rowNumber, this.error) : draft = null;

  final int rowNumber;
  final T? draft;
  final ImportRowError? error;
  bool get isReady => draft != null;
}

String _cell(List<String> row, Map<String, int> mapping, String key) {
  final col = mapping[key];
  if (col == null || col < 0 || col >= row.length) return '';
  return row[col].trim();
}

// ─────────────────────────────────────────────────────────────────
// Students
// ─────────────────────────────────────────────────────────────────

/// Internal control-flow for an unreadable fee cell (phase 14d).
class _FeeParseError implements Exception {
  const _FeeParseError(this.message);
  final String message;
}

/// Mapping key for a custom field column (phase 14g).
String customImportKey(String definitionId) => 'custom:$definitionId';

/// Coerce the row's mapped custom-field cells (phase 14g). An
/// unmapped field is skipped (admin's choice in the mapping step);
/// a mapped-but-invalid cell, or an empty cell for a required
/// field, is a row error — never silently dropped.
Map<String, dynamic> _customValuesForRow(
  List<String> row,
  Map<String, int> mapping,
  List<CustomFieldDefinition> customFields,
) {
  final out = <String, dynamic>{};
  for (final d in customFields) {
    if (!mapping.containsKey(customImportKey(d.id))) continue;
    final raw = _cell(row, mapping, customImportKey(d.id));
    final value = coerceCustomValue(d, raw);
    if (value == null) {
      if (d.isRequired) {
        throw FormatException('${d.labelUrdu} درج نہیں');
      }
      continue;
    }
    out[d.id] = value;
  }
  return out;
}

/// A validated student row, one step from a [Student]. When the
/// file's class matched no darja and «نئی جماعت بنائیں» is on,
/// [pendingDarjaName] carries the name to create at save time
/// (creation is a write, so it never happens during dry-run).
class StudentDraft {
  const StudentDraft({
    required this.name,
    required this.fatherName,
    required this.darjaId,
    required this.darjaName,
    required this.pendingDarjaName,
    required this.section,
    required this.rollNo,
    required this.phone,
    required this.address,
    required this.dateOfBirth,
    required this.dateOfAdmit,
    this.bFormNo,
    this.fatherCnic,
    this.motherName,
    this.motherCnic,
    this.fatherOccupation,
    this.guardianName,
    this.guardianRelation,
    this.guardianCnic,
    this.presentAddress,
    this.permanentAddress,
    this.district,
    this.whatsappNo,
    this.previousEducation,
    this.previousInstitution,
    this.previousDuration,
    this.desiredClass,
    this.familyNo,
    this.admissionFee,
    this.monthlyFee,
    this.customValues = const {},
  });

  final String name;
  final String fatherName;

  /// Matched darja id, or '' when [pendingDarjaName] is set.
  final String darjaId;
  final String darjaName;
  final String? pendingDarjaName;
  final String section;

  /// File's roll number, or '' = repository/server mints one.
  final String rollNo;
  final String? phone;
  final String? address;
  final String? dateOfBirth;
  final String dateOfAdmit;

  // Phase 14d admission fields (all optional).
  final String? bFormNo;
  final String? fatherCnic;
  final String? motherName;
  final String? motherCnic;
  final String? fatherOccupation;
  final String? guardianName;
  final String? guardianRelation;
  final String? guardianCnic;
  final String? presentAddress;
  final String? permanentAddress;
  final String? district;
  final String? whatsappNo;
  final String? previousEducation;
  final String? previousInstitution;
  final String? previousDuration;
  final String? desiredClass;
  final String? familyNo;
  final double? admissionFee;
  final double? monthlyFee;

  /// Custom field values (phase 14g), keyed by definition id.
  final Map<String, dynamic> customValues;

  Student toStudent({required String tenantId, required String darjaId}) {
    return Student(
      id: const Uuid().v4(),
      tenantId: tenantId,
      rollNo: rollNo,
      name: name,
      fatherName: fatherName,
      darjaId: darjaId,
      darjaName: darjaName,
      // Same convention as the admission dialog: classId carries the
      // darja UUID and the repository resolves it to a class row.
      classId: darjaId,
      className: darjaName,
      section: section,
      phone: phone,
      address: presentAddress ?? address,
      dateOfBirth: dateOfBirth,
      dateOfAdmit: dateOfAdmit,
      bFormNo: bFormNo,
      fatherCnic: fatherCnic,
      motherName: motherName,
      motherCnic: motherCnic,
      fatherOccupation: fatherOccupation,
      guardianName: guardianName,
      guardianRelation: guardianRelation,
      guardianCnic: guardianCnic,
      presentAddress: presentAddress ?? address,
      permanentAddress: permanentAddress,
      district: district,
      whatsappNo: whatsappNo,
      previousEducation: previousEducation,
      previousInstitution: previousInstitution,
      previousDuration: previousDuration,
      desiredClass: desiredClass,
      familyNo: familyNo,
      admissionFee: admissionFee,
      monthlyFee: monthlyFee,
      customValues: customValues,
    );
  }
}

const List<String> kImportSections = ['الف', 'ب', 'ج', 'د'];

/// Maps a section cell (`الف`, `A`, `2`, `سیکشن ب`) to الف/ب/ج/د,
/// or null when unrecognised.
String? parseImportSection(String raw) {
  var s = asciiDigits(raw.trim().toLowerCase());
  s = s.replaceFirst(RegExp(r'^(سیکشن|section)\s*[-:]?\s*'), '').trim();
  return switch (s) {
    'الف' || 'a' || '1' => 'الف',
    'ب' || 'b' || '2' => 'ب',
    'ج' || 'c' || '3' => 'ج',
    'د' || 'd' || '4' => 'د',
    _ => null,
  };
}

/// Splits `درجہ سوم (ب)` into (درجہ سوم, ب); plain values pass
/// through with a null section.
(String, String?) _splitClassSection(String raw) {
  final m = RegExp(r'^(.*?)\s*\(([^)]+)\)\s*$').firstMatch(raw.trim());
  if (m == null) return (raw.trim(), null);
  final section = parseImportSection(m.group(2)!);
  if (section == null) return (raw.trim(), null);
  return (m.group(1)!.trim(), section);
}

/// Validates student rows. [existingRollNos] are the tenant's live
/// roll numbers (duplicate file rolls are skipped, never reused).
/// [defaultDarja] covers rows/files with no class value;
/// [createMissingDarja] turns an unmatched class into a pending
/// creation instead of a row error.
List<PreparedRow<StudentDraft>> prepareStudentRows({
  required ParsedTable table,
  required Map<String, int> mapping,
  required List<Darja> darjas,
  required Set<String> existingRollNos,
  Darja? defaultDarja,
  bool createMissingDarja = false,
  required String todayIso,
  List<CustomFieldDefinition> customFields = const [],
}) {
  final usableDarjas = darjas
      .where((d) => d.id != null && d.id!.isNotEmpty && d.isActive)
      .toList();
  Darja? matchDarja(String value) {
    final needle = normalizeHeader(value);
    if (needle.isEmpty) return null;
    for (final d in usableDarjas) {
      if (normalizeHeader(d.nameUrdu) == needle ||
          normalizeHeader(d.nameEnglish) == needle) {
        return d;
      }
    }
    return null;
  }

  final seenRolls = {...existingRollNos.map((r) => r.trim())};
  final seenIdentities = <String>{};
  final out = <PreparedRow<StudentDraft>>[];

  for (var i = 0; i < table.rows.length; i++) {
    final row = table.rows[i];
    final rowNumber = table.rowNumbers[i];
    PreparedRow<StudentDraft> fail(String reason, [String? name]) =>
        PreparedRow.failed(
          rowNumber,
          ImportRowError(rowNumber: rowNumber, reasonUrdu: reason, name: name),
        );

    final name = _cell(row, mapping, 'name');
    if (name.isEmpty) {
      out.add(fail('نام درج نہیں'));
      continue;
    }
    final father = _cell(row, mapping, 'father_name');
    if (father.isEmpty) {
      out.add(fail('والد کا نام درج نہیں', name));
      continue;
    }

    // Class / darja resolution.
    final classRaw = _cell(row, mapping, 'class');
    final (className, suffixSection) = _splitClassSection(classRaw);
    Darja? darja;
    String? pendingDarjaName;
    if (className.isNotEmpty) {
      darja = matchDarja(className);
      if (darja == null) {
        if (createMissingDarja) {
          pendingDarjaName = className;
        } else {
          out.add(fail('جماعت نہیں ملی: $className', name));
          continue;
        }
      }
    } else if (defaultDarja != null) {
      darja = defaultDarja;
    } else {
      out.add(fail('جماعت درج نہیں', name));
      continue;
    }

    // Section: explicit column wins over the class-name suffix.
    final sectionRaw = _cell(row, mapping, 'section');
    String section;
    if (sectionRaw.isNotEmpty) {
      final parsed = parseImportSection(sectionRaw);
      if (parsed == null) {
        out.add(fail('سیکشن درست نہیں: $sectionRaw', name));
        continue;
      }
      section = parsed;
    } else {
      section = suffixSection ?? kImportSections.first;
    }

    // Roll number: file's when present and unique, else minted.
    final roll = _cell(row, mapping, 'roll_no');
    if (roll.isNotEmpty && seenRolls.contains(roll)) {
      out.add(fail('رول نمبر پہلے سے موجود ہے: $roll', name));
      continue;
    }

    // Dates.
    final dobRaw = _cell(row, mapping, 'date_of_birth');
    final dob = dobRaw.isEmpty ? null : parseImportDate(dobRaw);
    if (dobRaw.isNotEmpty && dob == null) {
      out.add(fail('تاریخ پیدائش درست نہیں: $dobRaw', name));
      continue;
    }
    final admitRaw = _cell(row, mapping, 'date_of_admit');
    final admit = admitRaw.isEmpty ? todayIso : parseImportDate(admitRaw);
    if (admit == null) {
      out.add(fail('تاریخ داخلہ درست نہیں: $admitRaw', name));
      continue;
    }

    // In-file duplicate identity (mirrors the repository guard:
    // same name + father + class). Existing-register duplicates are
    // caught by the repository at save time and reported then.
    final identity = '${normalizePersonName(name)}|'
        '${normalizePersonName(father)}|'
        '${darja?.id ?? 'new:$pendingDarjaName'}|$section';
    if (seenIdentities.contains(identity)) {
      out.add(fail('یہ طالب علم فائل میں پہلے آ چکا ہے', name));
      continue;
    }
    seenIdentities.add(identity);
    if (roll.isNotEmpty) seenRolls.add(roll);

    String? opt(String key) {
      final v = _cell(row, mapping, key);
      return v.isEmpty ? null : v;
    }

    // Fee rates: a typed-but-unreadable amount is a row error the
    // user must see, never silently dropped (phase 14d).
    double? feeOpt(String key, String labelUr) {
      final raw = _cell(row, mapping, key);
      if (raw.isEmpty) return null;
      final v = parseImportMoney(raw);
      if (v == null || v < 0) {
        throw _FeeParseError('$labelUr درست نہیں: $raw');
      }
      return v;
    }

    final double? admissionFee;
    final double? monthlyFee;
    try {
      admissionFee = feeOpt('admission_fee', 'داخلہ فیس');
      monthlyFee = feeOpt('monthly_fee', 'ماہانہ فیس');
    } on _FeeParseError catch (e) {
      out.add(fail(e.message, name));
      continue;
    }

    final Map<String, dynamic> customValues;
    try {
      customValues = _customValuesForRow(row, mapping, customFields);
    } on FormatException catch (e) {
      out.add(fail(e.message, name));
      continue;
    }

    final whatsapp = opt('whatsapp_no');
    // A sheet with only a WhatsApp column still yields a contact
    // number (pre-14d sheets mapped WhatsApp onto phone).
    final phone = opt('phone') ?? whatsapp;
    final address = opt('address');
    final presentAddress = opt('present_address') ?? address;
    out.add(PreparedRow.ok(
      rowNumber,
      StudentDraft(
        name: name,
        fatherName: father,
        darjaId: darja?.id ?? '',
        darjaName: darja?.nameUrdu ?? pendingDarjaName!,
        pendingDarjaName: pendingDarjaName,
        section: section,
        rollNo: roll,
        // Kept exactly as written; WhatsApp normalisation handles
        // formats later (phase 13b).
        phone: phone,
        address: presentAddress,
        dateOfBirth: dob,
        dateOfAdmit: admit,
        // CNIC/B-form: 13-digit values format 5-7-1, legacy shapes
        // pass through untouched — import never rejects them.
        bFormNo: formatCnic(opt('b_form_no')),
        fatherCnic: formatCnic(opt('father_cnic')),
        motherName: opt('mother_name'),
        motherCnic: formatCnic(opt('mother_cnic')),
        fatherOccupation: opt('father_occupation'),
        guardianName: opt('guardian_name'),
        guardianRelation: opt('guardian_relation'),
        guardianCnic: formatCnic(opt('guardian_cnic')),
        presentAddress: presentAddress,
        permanentAddress: opt('permanent_address'),
        district: opt('district'),
        whatsappNo: whatsapp,
        previousEducation: opt('previous_education'),
        previousInstitution: opt('previous_institution'),
        previousDuration: opt('previous_duration'),
        desiredClass:
            opt('desired_class') ?? (className.isEmpty ? null : className),
        familyNo: opt('family_no'),
        admissionFee: admissionFee,
        monthlyFee: monthlyFee,
        customValues: customValues,
      ),
    ));
  }
  return out;
}

// ─────────────────────────────────────────────────────────────────
// Staff
// ─────────────────────────────────────────────────────────────────

/// Duplicate key for staff: name + father + phone digits.
String staffImportKey(String name, String fatherName, String phone) =>
    '${normalizePersonName(name)}|${normalizePersonName(fatherName)}|'
    '${asciiDigits(phone).replaceAll(RegExp(r'\D'), '')}';

const Map<String, String> _departmentAliases = {
  'تعلیمی': 'تعلیمی',
  'teaching': 'تعلیمی',
  'academic': 'تعلیمی',
  'انتظامیہ': 'انتظامیہ',
  'admin': 'انتظامیہ',
  'administration': 'انتظامیہ',
  'مالیات': 'مالیات',
  'finance': 'مالیات',
  'accounts': 'مالیات',
};

/// Validates staff rows. [existingKeys] holds [staffImportKey]s of
/// the current register (empty when it could not be loaded — the
/// screen warns; in-file duplicates are still caught).
List<PreparedRow<Staff>> prepareStaffRows({
  required ParsedTable table,
  required Map<String, int> mapping,
  required String tenantId,
  required Set<String> existingKeys,
  required String todayIso,
  List<CustomFieldDefinition> customFields = const [],
}) {
  final seen = {...existingKeys};
  final out = <PreparedRow<Staff>>[];

  for (var i = 0; i < table.rows.length; i++) {
    final row = table.rows[i];
    final rowNumber = table.rowNumbers[i];
    PreparedRow<Staff> fail(String reason, [String? name]) =>
        PreparedRow.failed(
          rowNumber,
          ImportRowError(rowNumber: rowNumber, reasonUrdu: reason, name: name),
        );

    final name = _cell(row, mapping, 'name');
    if (name.isEmpty) {
      out.add(fail('نام درج نہیں'));
      continue;
    }
    final father = _cell(row, mapping, 'father_name');
    if (father.isEmpty) {
      out.add(fail('والد کا نام درج نہیں', name));
      continue;
    }
    final designation = _cell(row, mapping, 'designation');
    if (designation.isEmpty) {
      out.add(fail('عہدہ درج نہیں', name));
      continue;
    }
    final phone = _cell(row, mapping, 'phone');
    if (phone.isEmpty) {
      out.add(fail('فون نمبر درج نہیں', name));
      continue;
    }
    final salaryRaw = _cell(row, mapping, 'salary');
    final salary = parseImportMoney(salaryRaw);
    if (salary == null || salary <= 0) {
      out.add(fail(
        salaryRaw.isEmpty ? 'تنخواہ درج نہیں' : 'تنخواہ درست نہیں: $salaryRaw',
        name,
      ));
      continue;
    }
    final joiningRaw = _cell(row, mapping, 'joining_date');
    final joining = joiningRaw.isEmpty ? todayIso : parseImportDate(joiningRaw);
    if (joining == null) {
      out.add(fail('تاریخ شمولیت درست نہیں: $joiningRaw', name));
      continue;
    }
    final key = staffImportKey(name, father, phone);
    if (seen.contains(key)) {
      out.add(fail('یہ عملہ پہلے سے موجود ہے', name));
      continue;
    }
    seen.add(key);

    final Map<String, dynamic> customValues;
    try {
      customValues = _customValuesForRow(row, mapping, customFields);
    } on FormatException catch (e) {
      out.add(fail(e.message, name));
      continue;
    }

    final departmentRaw = _cell(row, mapping, 'department');
    final department = departmentRaw.isEmpty
        ? 'تعلیمی'
        : (_departmentAliases[departmentRaw.toLowerCase()] ?? departmentRaw);
    final cnic = _cell(row, mapping, 'cnic');

    out.add(PreparedRow.ok(
      rowNumber,
      Staff(
        id: const Uuid().v4(),
        tenantId: tenantId,
        name: name,
        fatherName: father,
        designation: designation,
        phone: phone,
        joiningDate: joining,
        department: department,
        salary: salary,
        cnic: cnic.isEmpty ? null : cnic,
        customValues: customValues,
      ),
    ));
  }
  return out;
}

// ─────────────────────────────────────────────────────────────────
// Execution
// ─────────────────────────────────────────────────────────────────

/// Saves prepared rows one by one. [save] throws on failure; the
/// row is then skipped with [errorReason]'s Urdu text and the run
/// continues. [isCancelled] is checked before every row.
Future<ImportOutcome> runImport<T>({
  required List<PreparedRow<T>> rows,
  required Future<void> Function(T draft) save,
  required bool Function() isCancelled,
  void Function(int processed, int total)? onProgress,
  String Function(Object error)? errorReason,
}) async {
  var imported = 0;
  final skipped = <ImportRowError>[];
  var cancelled = false;

  for (var i = 0; i < rows.length; i++) {
    if (isCancelled()) {
      cancelled = true;
      break;
    }
    final row = rows[i];
    if (!row.isReady) {
      skipped.add(row.error!);
    } else {
      try {
        await save(row.draft as T);
        imported++;
      } catch (e) {
        skipped.add(ImportRowError(
          rowNumber: row.rowNumber,
          reasonUrdu: errorReason?.call(e) ?? 'محفوظ نہیں ہو سکا',
          name: _draftName(row.draft),
        ));
      }
    }
    onProgress?.call(i + 1, rows.length);
  }

  return ImportOutcome(
    totalRows: rows.length,
    imported: imported,
    skipped: skipped,
    cancelled: cancelled,
  );
}

String? _draftName(Object? draft) => switch (draft) {
      StudentDraft(:final name) => name,
      Staff(:final name) => name,
      _ => null,
    };

/// Urdu reason for a student save failure. The repository's
/// duplicate guard gets its own honest wording; anything else is a
/// plain save failure (details go to the app log at the call site).
String studentSaveErrorReason(Object error) =>
    error is DuplicateStudentException
        ? 'یہ طالب علم پہلے سے موجود ہے (نام + والد + جماعت)'
        : 'محفوظ نہیں ہو سکا — دوبارہ کوشش کریں';

// ─────────────────────────────────────────────────────────────────
// Template
// ─────────────────────────────────────────────────────────────────

/// Sample rows for the downloadable template, per kind. Headers are
/// the Urdu field labels so auto-detection maps the filled template
/// back perfectly.
List<List<String>> importTemplateRows(ImportKind kind) {
  final fields = importFieldsFor(kind);
  final headers = [for (final f in fields) f.labelUrdu];
  final examples = kind == ImportKind.students
      ? const [
          [
            'احمد رضا',
            'محمد اسلم',
            'درجہ سوم',
            'الف',
            '',
            '03001234567',
            '2015-03-12',
            '',
            'محلہ اسلام آباد، لاہور',
            '35202-1234567-1',
            '35202-7654321-2',
            'فاطمہ بی بی',
            '',
            'مزدور',
            '',
            '',
            '',
            'محلہ اسلام آباد، لاہور',
            'گاؤں چک نمبر 12، قصور',
            'لاہور',
            '03001234567',
            'ناظرہ قرآن',
            'جامعہ اسلامیہ لاہور',
            'دو سال',
            'درجہ سوم',
            '',
            '2000',
            '1500',
          ],
          [
            'بلال احمد',
            'عبدالرحمٰن',
            'حفظ',
            'ب',
            '',
            '03219876543',
            '',
            '',
            '',
          ],
        ]
      : const [
          [
            'مولانا محمد یوسف',
            'حاجی عبداللہ',
            'استاد حفظ',
            '03001234567',
            '35000',
            'تعلیمی',
            '2024-01-15',
            '',
          ],
          [
            'قاری احمد علی',
            'محمد رمضان',
            'استاد ناظرہ',
            '03219876543',
            '30000',
            'تعلیمی',
            '',
            '',
          ],
        ];
  // Pad short examples so every row aligns with the header count
  // even as optional fields are added.
  return [
    headers,
    for (final row in examples)
      [
        for (var i = 0; i < headers.length; i++) i < row.length ? row[i] : '',
      ],
  ];
}

/// Template as .xlsx bytes (shared like report exports).
List<int> buildImportTemplateXlsx(ImportKind kind) {
  final rows = importTemplateRows(kind);
  final workbook = Excel.createExcel();
  final sheet = workbook[workbook.getDefaultSheet() ?? 'Sheet1'];
  for (var r = 0; r < rows.length; r++) {
    sheet.appendRow([for (final c in rows[r]) TextCellValue(c)]);
    if (r == 0) {
      for (var c = 0; c < rows[r].length; c++) {
        sheet
            .cell(CellIndex.indexByColumnRow(columnIndex: c, rowIndex: 0))
            .cellStyle = CellStyle(bold: true);
      }
    }
  }
  return workbook.encode() ?? const [];
}

/// Template as CSV text with BOM (Excel opens Urdu correctly).
String buildImportTemplateCsv(ImportKind kind) {
  final rows = importTemplateRows(kind);
  String esc(String v) => v.contains(',') || v.contains('"') || v.contains('\n')
      ? '"${v.replaceAll('"', '""')}"'
      : v;
  return '\uFEFF${rows.map((r) => r.map(esc).join(',')).join('\r\n')}\r\n';
}
