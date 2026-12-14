import '../../../data/models/grade_bands.dart';

/// رپورٹ ڈیٹا ماڈلز
/// Plain data holders for the reporting engine. All populated from the
/// local Drift database — see report_data.dart.

/// A student with the fields reports need (typed columns + data JSON).
class ReportStudent {
  final String id;
  final String name;
  final String? rollNo;
  final String? classId;
  final String? className;
  final String? darjaName;
  final String? fatherName;
  final String? dateOfBirth;
  final String? dateOfAdmit;
  final String? phone;
  final String? address;

  /// Class section (الف/ب/ج/د); null/empty when not assigned.
  final String? section;

  /// Lifecycle: active | left | transferred | graduated.
  final String? status;

  /// Remote photo URL when recorded. Reports are offline — builders
  /// draw a placeholder/initial unless bytes are already local.
  final String? photoUrl;

  // ── Phase 14d admission fields (migration 071) ────────────────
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
  final bool docFatherCnicReceived;
  final bool docBFormReceived;
  final bool docPreviousCertificateReceived;

  /// Custom field values (phase 14g), keyed by definition id.
  final Map<String, dynamic> customValues;

  const ReportStudent({
    required this.id,
    required this.name,
    this.rollNo,
    this.classId,
    this.className,
    this.darjaName,
    this.fatherName,
    this.dateOfBirth,
    this.dateOfAdmit,
    this.phone,
    this.address,
    this.section,
    this.status,
    this.photoUrl,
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
    this.docFatherCnicReceived = false,
    this.docBFormReceived = false,
    this.docPreviousCertificateReceived = false,
    this.customValues = const {},
  });

  int? get admissionFeePaisa =>
      admissionFee == null ? null : (admissionFee! * 100).round();
  int? get monthlyFeePaisa =>
      monthlyFee == null ? null : (monthlyFee! * 100).round();

  /// Present address with legacy fallback (pre-071 rows).
  String? get effectivePresentAddress => presentAddress ?? address;
}

class ReportClass {
  final String id;
  final String name;
  final String? darjaId;
  final String? darjaName;
  const ReportClass({
    required this.id,
    required this.name,
    this.darjaId,
    this.darjaName,
  });
}

class ReportDarja {
  final String id;
  final String name;
  const ReportDarja({required this.id, required this.name});
}

class ReportExam {
  final String id;
  final String name;
  final String? classId;
  final String? className;
  final String? examDate;
  const ReportExam({
    required this.id,
    required this.name,
    this.classId,
    this.className,
    this.examDate,
  });
}

class ReportStaff {
  final String id;
  final String name;
  final String? designation;
  final String? phone;

  /// Custom field values (phase 14g), keyed by definition id.
  final Map<String, dynamic> customValues;
  const ReportStaff({
    required this.id,
    required this.name,
    this.designation,
    this.phone,
    this.customValues = const {},
  });
}

/// One attendance mark. Status ∈ present | absent | leave | late.
/// Phase 13c: [timingId] identifies the register; summaries collapse
/// marks to one status per student per day across timings.
class AttendanceMark {
  final String studentId;
  final String date; // YYYY-MM-DD
  final String status;
  final String? timingId;
  const AttendanceMark({
    required this.studentId,
    required this.date,
    required this.status,
    this.timingId,
  });
}

/// Aggregated attendance for one student.
class AttendanceSummary {
  final String studentId;
  final String studentName;
  final String? rollNo;
  int present = 0;
  int absent = 0;
  int leave = 0;
  int late = 0;

  /// Statuses outside present/absent/leave/late. Never counted as
  /// present — unknown data must not inflate attendance.
  int unknown = 0;

  AttendanceSummary({
    required this.studentId,
    required this.studentName,
    this.rollNo,
  });

  int get marked => present + absent + leave + late + unknown;

  /// (present + late) / marked — late counts as attended. Unknown
  /// statuses lower the percentage honestly instead of being
  /// silently counted as present.
  double? get percentage =>
      marked == 0 ? null : (present + late) * 100.0 / marked;
}

class ReportInvoice {
  final String id;
  final String studentId;
  final String? invoiceNumber;
  final String? billingMonth;
  final String? issueDate;
  final String? dueDate;
  final String status;

  // Money is integer paisa (Wave H, Code N4); rupees getters below
  // are display-boundary only. Constructor still takes rupees.
  final int totalPaisa;
  final int amountPaidPaisa;
  final int discountTotalPaisa;

  ReportInvoice({
    required this.id,
    required this.studentId,
    this.invoiceNumber,
    this.billingMonth,
    this.issueDate,
    this.dueDate,
    required this.status,
    required double total,
    double amountPaid = 0,
    double discountTotal = 0,
  })  : totalPaisa = (total * 100).round(),
        amountPaidPaisa = (amountPaid * 100).round(),
        discountTotalPaisa = (discountTotal * 100).round();

  double get total => totalPaisa / 100;
  double get amountPaid => amountPaidPaisa / 100;
  double get discountTotal => discountTotalPaisa / 100;

  /// Server `balance_due` is generated as total − amount_paid, and
  /// `total` is ALREADY net of discount (014) — subtracting the
  /// discount again here understated dues and could print a false
  /// clearance on a leaving certificate (phase 14c fix).
  int get balanceDuePaisa => totalPaisa - amountPaidPaisa;
  double get balanceDue => balanceDuePaisa / 100;
}

/// Truthful outstanding balance from invoices alone: only issued /
/// partially-paid / overdue invoices count (draft, cancelled, void
/// and paid never do), each floored at zero. Payments are NOT added
/// again — posting a payment already raises `amount_paid` (014/048),
/// so counting payment rows too double-subtracts and can falsely
/// clear a student. Unallocated advance payments are ignored, which
/// can only overstate dues, never understate them.
int outstandingBalancePaisa(Iterable<ReportInvoice> invoices) {
  var sum = 0;
  for (final i in invoices) {
    if (i.status == 'issued' ||
        i.status == 'partially_paid' ||
        i.status == 'overdue') {
      final b = i.balanceDuePaisa;
      if (b > 0) sum += b;
    }
  }
  return sum;
}

/// Rupees view of [outstandingBalancePaisa] (display boundary).
double outstandingBalance(Iterable<ReportInvoice> invoices) =>
    outstandingBalancePaisa(invoices) / 100;

/// The dues sentence printed on a leaving certificate. The owner's
/// clearance wording is used ONLY when the balance is actually
/// clear; otherwise the remaining amount is stated plainly.
String duesLineUrdu(double balance) => (balance * 100).round() > 50
    ? 'مذکورہ طالب/طالبہ کے ذمہ مدرسہ کے واجبات میں سے '
        '${fmtMoney(balance)} روپے بقایا ہیں۔'
    : 'مذکورہ طالب/طالبہ کے ذمہ مدرسہ کے تمام واجبات ادا ہو چکے ہیں۔';

class ReportPayment {
  final String id;
  final String? studentId;
  final String? invoiceId;
  final int amountPaisa;
  final String? paymentDate;
  final String? method;
  final String? notes;

  ReportPayment({
    required this.id,
    this.studentId,
    this.invoiceId,
    required double amount,
    this.paymentDate,
    this.method,
    this.notes,
  }) : amountPaisa = (amount * 100).round();

  double get amount => amountPaisa / 100;
}

class ReportInvoiceItem {
  final String description;
  final int amountPaisa;
  ReportInvoiceItem({required this.description, required double amount})
      : amountPaisa = (amount * 100).round();
  double get amount => amountPaisa / 100;
}

/// One exam result row (per subject).
class ReportResult {
  final String examId;
  final String studentId;
  final String subject;

  /// Null when the DB row has no usable marks — never presented as 0.
  final double? obtained;
  final double? totalMarks;

  const ReportResult({
    required this.examId,
    required this.studentId,
    required this.subject,
    this.obtained,
    this.totalMarks,
  });

  /// Only rows with both values (and a positive total) feed totals,
  /// percentages and rankings.
  bool get usable => obtained != null && totalMarks != null && totalMarks! > 0;

  double? get percent => usable ? obtained! * 100.0 / totalMarks! : null;
}

/// Aggregated exam outcome for one student.
class ExamOutcome {
  final String studentId;
  final String studentName;
  final String? rollNo;
  double obtained = 0;
  double total = 0;
  int position = 0;

  /// False when no usable marks exist for this student in the exam —
  /// such students are left unranked (position 0) rather than ranked
  /// on synthetic zeroes.
  bool hasMarks = false;

  ExamOutcome({
    required this.studentId,
    required this.studentName,
    this.rollNo,
  });

  double? get percentage => total <= 0 ? null : obtained * 100.0 / total;
}

/// Assigns dense-ranking positions (1-based) by [ExamOutcome.obtained],
/// descending, over the students with [ExamOutcome.hasMarks] == true.
/// Students without usable marks keep position 0 (unranked).
///
/// Extracted from `ReportData.examOutcomes` for unit testing — the
/// algorithm is unchanged (ties share a rank; the next distinct score
/// takes rank+1).
void assignDensePositions(Iterable<ExamOutcome> outcomes) {
  final ranked = outcomes.where((o) => o.hasMarks).toList()
    ..sort((a, b) => b.obtained.compareTo(a.obtained));
  var rank = 0;
  double? last;
  for (final o in ranked) {
    if (last == null || o.obtained < last) {
      rank++;
      last = o.obtained;
    }
    o.position = rank;
  }
}

/// Income or expense ledger entry.
class MoneyEntry {
  final String id;
  final bool isIncome;
  final int? amountPaisa; // null when the cached row has no parseable amount
  final String? entryDate; // YYYY-MM-DD
  final String? category;
  final String? description;

  MoneyEntry({
    required this.id,
    required this.isIncome,
    double? amount,
    this.entryDate,
    this.category,
    this.description,
  }) : amountPaisa = amount == null ? null : (amount * 100).round();

  double? get amount => amountPaisa == null ? null : amountPaisa! / 100;
}

/// Shared grading scale (documented in docs/REPORTING.md).
///
/// REG-P2-023: this used to carry its OWN copy of the scale (Latin
/// A+ … F) while `result.dart` carried another (Urdu الف+ … فیل), so
/// the same percentage graded differently in the app and in reports.
/// Both readers now use the single source in `grade_bands.dart`:
/// [GradeBands.defaults] (Urdu scale) unless the caller's tenant
/// bands are passed. The tenant override lives in
/// `tenant_settings.grade_bands` (migration 058).
String gradeFor(double? percentage, [GradeBands? bands]) =>
    (bands ?? GradeBands.defaults).gradeFor(percentage);

String fmtMoney(double v) => v.toStringAsFixed(v % 1 == 0 ? 0 : 2);
