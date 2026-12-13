/// تنخواہ — ماڈلز (Phase 14e, migration 072)
///
/// A salary payment is a `salary_payments` row linked to a posted
/// finance `expenses` row (category 'salary'); the ledger row
/// carries the NET amount. Gross/deductions/net are integer paisa
/// end-to-end; the DB stores NUMERIC(14,2) rupees and enforces
/// net = gross − deductions with a CHECK.
library;

import '../../core/utils/input_bounds.dart';
import '../../core/utils/json_parse.dart';

import 'finance.dart';
import 'staff.dart';

/// One salary payment (posted; draft/void exist in the schema for
/// a future reversal flow — the RPC only ever writes posted).
class SalaryPayment {
  final String id;
  final String tenantId;
  final String staffId;
  final String? expenseId;

  /// 'YYYY-MM'.
  final String salaryMonth;
  final int grossPaisa;
  final int advanceDeductionPaisa;
  final int absenceDeductionPaisa;
  final int otherDeductionPaisa;
  final String? deductionNote;
  final int netPaisa;
  final PaymentMethod method;
  final DateTime paidOn;
  final DocStatus status;
  final String? payslipNumber;
  final String? notes;

  const SalaryPayment({
    required this.id,
    required this.tenantId,
    required this.staffId,
    this.expenseId,
    required this.salaryMonth,
    required this.grossPaisa,
    this.advanceDeductionPaisa = 0,
    this.absenceDeductionPaisa = 0,
    this.otherDeductionPaisa = 0,
    this.deductionNote,
    required this.netPaisa,
    this.method = PaymentMethod.cash,
    required this.paidOn,
    this.status = DocStatus.posted,
    this.payslipNumber,
    this.notes,
  });

  int get totalDeductionPaisa =>
      advanceDeductionPaisa + absenceDeductionPaisa + otherDeductionPaisa;

  double get grossRupees => grossPaisa / 100;
  double get netRupees => netPaisa / 100;
  double get totalDeductionRupees => totalDeductionPaisa / 100;

  bool get isPosted => status == DocStatus.posted;

  static int _paisa(Object? v) => jsonPaisa(v);

  factory SalaryPayment.fromJson(Map<String, dynamic> j) => SalaryPayment(
        id: jsonString(j['id']),
        tenantId: jsonString(j['tenant_id']),
        staffId: jsonString(j['staff_id']),
        expenseId: jsonStringOrNull(j['expense_id']),
        salaryMonth: jsonString(j['salary_month']),
        grossPaisa: _paisa(j['gross_amount']),
        advanceDeductionPaisa: _paisa(j['advance_deduction']),
        absenceDeductionPaisa: _paisa(j['absence_deduction']),
        otherDeductionPaisa: _paisa(j['other_deduction']),
        deductionNote: jsonStringOrNull(j['deduction_note']),
        netPaisa: _paisa(j['net_amount']),
        method: PaymentMethod.fromDb(jsonStringOrNull(j['method'])),
        paidOn: DateTime.tryParse(jsonString(j['paid_on'])) ?? DateTime.now(),
        status: DocStatus.fromDb(jsonStringOrNull(j['status'])),
        payslipNumber: jsonStringOrNull(j['payslip_number']),
        notes: jsonStringOrNull(j['notes']),
      );
}

/// Result of the `salary_pay` RPC (072).
class PaidSalary {
  final String id;
  final String? payslipNumber;
  final String? expenseId;

  /// True when an idempotent retry returned the original row.
  final bool alreadyExisted;

  const PaidSalary({
    required this.id,
    this.payslipNumber,
    this.expenseId,
    this.alreadyExisted = false,
  });

  factory PaidSalary.fromJson(Map<String, dynamic> j) => PaidSalary(
        id: jsonString(j['id']),
        payslipNumber: jsonStringOrNull(j['payslip_number']),
        expenseId: jsonStringOrNull(j['expense_id']),
        alreadyExisted: j['already_existed'] == true,
      );
}

/// Net-pay arithmetic + validation, shared by the pay form and
/// tests. The server re-checks everything (072); this only keeps
/// the form honest before the call.
abstract class SalaryMath {
  /// Net paisa for [grossPaisa] minus the three deductions.
  static int netPaisa({
    required int grossPaisa,
    int advancePaisa = 0,
    int absencePaisa = 0,
    int otherPaisa = 0,
  }) =>
      grossPaisa - advancePaisa - absencePaisa - otherPaisa;

  /// Urdu error when the figures cannot be paid, else null.
  static String? validate({
    required int grossPaisa,
    int advancePaisa = 0,
    int absencePaisa = 0,
    int otherPaisa = 0,
  }) {
    if (grossPaisa <= 0) return 'تنخواہ کی رقم درست درج کریں';
    if (grossPaisa > kMaxAmountRupees * 100) {
      return 'رقم بہت بڑی ہے — ہندسے دوبارہ چیک کریں';
    }
    if (advancePaisa < 0 || absencePaisa < 0 || otherPaisa < 0) {
      return 'کٹوتی منفی نہیں ہو سکتی';
    }
    if (netPaisa(
          grossPaisa: grossPaisa,
          advancePaisa: advancePaisa,
          absencePaisa: absencePaisa,
          otherPaisa: otherPaisa,
        ) <=
        0) {
      return 'کٹوتی تنخواہ کے برابر یا زیادہ ہے';
    }
    return null;
  }
}

/// One staff row of the salary home for a month: the staff member,
/// their configured salary, and the posted payment if already paid.
class StaffSalaryRow {
  final Staff staff;
  final SalaryPayment? payment;

  const StaffSalaryRow({required this.staff, this.payment});

  bool get isPaid => payment != null && payment!.isPosted;

  /// Configured monthly salary in paisa (0 when unset — the form
  /// then asks for the amount instead of inventing one).
  int get configuredPaisa => ((staff.salary ?? 0) * 100).round();
}

/// Month summary over staff rows: what is paid, what remains.
/// Remaining counts configured salaries of unpaid staff only.
class SalaryMonthSummary {
  final int paidNetPaisa;
  final int remainingPaisa;
  final int paidCount;
  final int unpaidCount;

  const SalaryMonthSummary({
    required this.paidNetPaisa,
    required this.remainingPaisa,
    required this.paidCount,
    required this.unpaidCount,
  });

  static SalaryMonthSummary of(List<StaffSalaryRow> rows) {
    var paidNet = 0;
    var remaining = 0;
    var paid = 0;
    var unpaid = 0;
    for (final r in rows) {
      if (r.isPaid) {
        paidNet += r.payment!.netPaisa;
        paid++;
      } else {
        remaining += r.configuredPaisa;
        unpaid++;
      }
    }
    return SalaryMonthSummary(
      paidNetPaisa: paidNet,
      remainingPaisa: remaining,
      paidCount: paid,
      unpaidCount: unpaid,
    );
  }
}

/// 'YYYY-MM' for the month containing [d].
String salaryMonthOf(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}';

/// Shift a 'YYYY-MM' month by [delta] months.
String shiftSalaryMonth(String yearMonth, int delta) {
  final parts = yearMonth.split('-');
  final y = int.tryParse(parts.first) ?? DateTime.now().year;
  final m = (parts.length > 1 ? int.tryParse(parts[1]) : null) ?? 1;
  final shifted = DateTime(y, m + delta);
  return salaryMonthOf(shifted);
}
