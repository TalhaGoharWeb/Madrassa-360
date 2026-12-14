/// قسطیں — فیس قسط منصوبہ ماڈل
/// Fee installment plan model (Phase 15c, migration 077).
///
/// A plan is a SCHEDULE over the existing fee rows, never a second
/// ledger. Dues still come only from `fees.amount_due -
/// amount_paid` (14c truthfulness rule). The plan stores
/// [baselinePaidPaisa] = sum of the student's `fees.amount_paid`
/// when the plan was created; progress is
/// `currentPaid - baseline` clamped to [0, total], allocated
/// oldest-installment-first. The same amount_paid the dues list
/// reads drives the plan, so a payment can never count twice.
library;

import '../../core/utils/json_parse.dart';

/// One scheduled installment (schedule only — paid state derived).
class FeeInstallment {
  final String? id;
  final int seq;
  final int amountPaisa;
  final DateTime dueOn;

  const FeeInstallment({
    this.id,
    required this.seq,
    required this.amountPaisa,
    required this.dueOn,
  });

  factory FeeInstallment.fromJson(Map<String, dynamic> j) => FeeInstallment(
        id: jsonStringOrNull(j['id']),
        seq: jsonInt(j['seq']),
        amountPaisa: jsonInt(j['amount_paisa']),
        dueOn: jsonDate(j['due_on']) ?? DateTime.now(),
      );
}

enum InstallmentState { paid, partial, overdue, upcoming }

/// An installment with its derived paid state.
class InstallmentView {
  final FeeInstallment installment;
  final int paidPaisa;
  final InstallmentState state;

  const InstallmentView({
    required this.installment,
    required this.paidPaisa,
    required this.state,
  });

  int get remainingPaisa => installment.amountPaisa - paidPaisa;
}

class FeeInstallmentPlan {
  final String id;
  final String tenantId;
  final String studentId;
  final int totalPaisa;
  final int baselinePaidPaisa;
  final int installmentCount;
  final String status; // active | cancelled | completed
  final String? note;
  final List<FeeInstallment> installments;

  const FeeInstallmentPlan({
    required this.id,
    required this.tenantId,
    required this.studentId,
    required this.totalPaisa,
    required this.baselinePaidPaisa,
    required this.installmentCount,
    required this.status,
    this.note,
    this.installments = const [],
  });

  bool get isActive => status == 'active';

  factory FeeInstallmentPlan.fromJson(Map<String, dynamic> j) {
    final rows = j['fee_installments'];
    final installments = (rows is List ? rows : const [])
        .whereType<Map<dynamic, dynamic>>()
        .map((r) => FeeInstallment.fromJson(Map<String, dynamic>.from(r)))
        .toList()
      ..sort((a, b) => a.seq.compareTo(b.seq));
    return FeeInstallmentPlan(
      id: jsonString(j['id']),
      tenantId: jsonString(j['tenant_id']),
      studentId: jsonString(j['student_id']),
      totalPaisa: jsonInt(j['total_paisa']),
      baselinePaidPaisa: jsonInt(j['baseline_paid_paisa']),
      installmentCount: jsonInt(j['installment_count']),
      status: jsonString(j['status'], 'active'),
      note: jsonStringOrNull(j['note']),
      installments: installments,
    );
  }

  /// Rupees paid toward this plan given the student's CURRENT total
  /// `fees.amount_paid` (rupees, the dues source of truth).
  int progressPaisa(double currentTotalPaidRupees) {
    final paid = (currentTotalPaidRupees * 100).round() - baselinePaidPaisa;
    if (paid < 0) return 0;
    if (paid > totalPaisa) return totalPaisa;
    return paid;
  }

  /// Allocate [progressPaisa] oldest-first; state per installment
  /// against [today] (date-only comparison).
  List<InstallmentView> allocate(int progressPaisa, DateTime today) {
    final day = DateTime(today.year, today.month, today.day);
    var left = progressPaisa;
    final views = <InstallmentView>[];
    for (final inst in installments) {
      final paid = left >= inst.amountPaisa ? inst.amountPaisa : left;
      left -= paid;
      final due = DateTime(inst.dueOn.year, inst.dueOn.month, inst.dueOn.day);
      final state = paid >= inst.amountPaisa
          ? InstallmentState.paid
          : paid > 0
              ? InstallmentState.partial
              : due.isBefore(day)
                  ? InstallmentState.overdue
                  : InstallmentState.upcoming;
      views.add(
          InstallmentView(installment: inst, paidPaisa: paid, state: state));
    }
    return views;
  }

  /// First not-fully-paid installment, or null when complete.
  InstallmentView? nextDue(double currentTotalPaidRupees, DateTime today) {
    for (final v in allocate(progressPaisa(currentTotalPaidRupees), today)) {
      if (v.state != InstallmentState.paid) return v;
    }
    return null;
  }

  int overdueCount(double currentTotalPaidRupees, DateTime today) =>
      allocate(progressPaisa(currentTotalPaidRupees), today)
          .where((v) => v.state == InstallmentState.overdue)
          .length;
}

/// Split [totalPaisa] into [count] monthly installments starting
/// [firstDue]. Equal shares rounded DOWN to whole rupees; the
/// remainder lands on the LAST installment so the schedule always
/// sums exactly to the total. Due dates step monthly, clamping the
/// day to the target month's length (31 Jan → 28/29 Feb).
List<FeeInstallment> splitInstallments({
  required int totalPaisa,
  required int count,
  required DateTime firstDue,
}) {
  assert(count >= 1 && count <= 60);
  assert(totalPaisa > 0);
  if (totalPaisa ~/ 100 < count) {
    throw ArgumentError('قسطوں کی تعداد کل رقم (روپے) سے زیادہ نہیں ہو سکتی');
  }
  final shareRupees = (totalPaisa ~/ 100) ~/ count;
  final sharePaisa = shareRupees * 100;
  final result = <FeeInstallment>[];
  var allocated = 0;
  for (var i = 0; i < count; i++) {
    final isLast = i == count - 1;
    final amount = isLast ? totalPaisa - allocated : sharePaisa;
    allocated += amount;
    result.add(FeeInstallment(
      seq: i + 1,
      amountPaisa: amount,
      dueOn: addMonthsClamped(firstDue, i),
    ));
  }
  return result;
}

DateTime addMonthsClamped(DateTime date, int months) {
  final monthIndex = date.month - 1 + months;
  final year = date.year + monthIndex ~/ 12;
  final month = monthIndex % 12 + 1;
  final lastDay = DateTime(year, month + 1, 0).day;
  final day = date.day > lastDay ? lastDay : date.day;
  return DateTime(year, month, day);
}

String installmentDateStr(DateTime d) => '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';
