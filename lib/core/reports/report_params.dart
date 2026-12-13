/// رپورٹ پیرامیٹرز
/// Report parameters + catalog model — Phase 6 reporting engine.
///
/// Every report is generated from the LOCAL Drift database only
/// (offline-first). [ReportParams] carries the tenant scope plus the
/// optional filters the hub screen collects.

/// Report families shown as tabs in the hub.
enum ReportCategory {
  student, // طلبہ — per-student documents & statements
  admin, // انتظامیہ — registers & summaries
}

/// Filter + generation parameters for one report run.
class ReportParams {
  final String tenantId;
  final String? studentId;
  final String? classId;
  final String? darjaId;
  final String? examId;
  final DateTime? from; // inclusive, date part only
  final DateTime? to; // inclusive, date part only

  // ── Document options (phase 14c certificates/cards) ──
  /// Conduct grade printed on certificates (ممتاز/اچھا/تسلی بخش).
  final String? conductGrade;

  /// Leaving reason (منتقلی/والدین کی درخواست/… free text allowed).
  final String? leavingReason;

  /// Certificate issue date; defaults to today in builders.
  final DateTime? issueDate;

  /// Leaving date for the transfer certificate; defaults to today.
  final DateTime? leavingDate;

  /// Certificate serial printed on the document. No issuance registry
  /// exists yet (REG-P2-026) — the form prefills an editable value.
  final String? serialNo;

  /// Session label for ID cards, e.g. «2026-27».
  final String? sessionYear;

  /// ID card: print guardian phone when recorded.
  final bool showGuardianPhone;

  /// ID/admit cards: generate for the whole class instead of one
  /// student (classId must be set).
  final bool wholeClass;

  // ── Admission documents (phase 14d) ──
  /// Blank داخلہ فارم for hand-filling (no student needed).
  final bool blankForm;

  /// Sharait text override for previewing edits before saving;
  /// null = tenant rules / app default.
  final String? rulesOverride;

  /// Wifaq form: exam/darja title printed on the form, e.g.
  /// «درجہ عالیہ بنات سال دوم». Falls back to the selected exam
  /// name, then the student's darja.
  final String? examTitle;

  /// Wifaq form: district override (else the student's district).
  final String? district;

  /// Wifaq form: previous-year board roll number.
  final String? previousRollNo;

  /// Wifaq form: editable subject list (one per line or comma
  /// separated). Empty = subjects recorded for the selected exam.
  final String? subjectsText;

  const ReportParams({
    required this.tenantId,
    this.studentId,
    this.classId,
    this.darjaId,
    this.examId,
    this.from,
    this.to,
    this.conductGrade,
    this.leavingReason,
    this.issueDate,
    this.leavingDate,
    this.serialNo,
    this.sessionYear,
    this.showGuardianPhone = false,
    this.wholeClass = false,
    this.blankForm = false,
    this.rulesOverride,
    this.examTitle,
    this.district,
    this.previousRollNo,
    this.subjectsText,
  });

  /// `YYYY-MM-DD` or null.
  static String? _d(DateTime? d) => d == null
      ? null
      : '${d.year.toString().padLeft(4, '0')}-'
          '${d.month.toString().padLeft(2, '0')}-'
          '${d.day.toString().padLeft(2, '0')}';

  String? get fromIso => _d(from);
  String? get toIso => _d(to);

  bool get hasDateRange => from != null || to != null;
}

/// Static catalog entry for one report.
class ReportDefinition {
  final String id;
  final String titleEn;
  final String titleUr;
  final String descriptionEn;
  final String descriptionUr;
  final ReportCategory category;
  final bool needsStudent;
  final bool needsClass;
  final bool needsDarja;
  final bool needsExam;
  final bool needsDateRange;

  /// True when CSV/XLSX export is meaningful (tabular data).
  final bool tabular;

  const ReportDefinition({
    required this.id,
    required this.titleEn,
    required this.titleUr,
    required this.descriptionEn,
    required this.descriptionUr,
    required this.category,
    this.needsStudent = false,
    this.needsClass = false,
    this.needsDarja = false,
    this.needsExam = false,
    this.needsDateRange = false,
    this.tabular = false,
  });
}
