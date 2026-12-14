/// فیس ماڈل (Supabase)
/// Fee model — maps to the public.fees table

import '../../core/utils/json_parse.dart';

/// حاضری کی حالت — Fee payment status (mirrors DB CHECK constraint)
enum FeeStatus { paid, partial, pending, pastDue }

extension FeeStatusX on FeeStatus {
  String get urduLabel {
    switch (this) {
      case FeeStatus.paid:
        return 'ادا شدہ';
      case FeeStatus.partial:
        return 'جزوی';
      case FeeStatus.pending:
        return 'زیر التواء';
      case FeeStatus.pastDue:
        return 'واجب الادا';
    }
  }

  /// Maps Supabase snake_case value to enum.
  static FeeStatus fromString(String? s) {
    switch (s) {
      case 'paid':
        return FeeStatus.paid;
      case 'partial':
        return FeeStatus.partial;
      case 'past_due':
        return FeeStatus.pastDue;
      default:
        return FeeStatus.pending;
    }
  }

  String get dbValue {
    switch (this) {
      case FeeStatus.paid:
        return 'paid';
      case FeeStatus.partial:
        return 'partial';
      case FeeStatus.pending:
        return 'pending';
      case FeeStatus.pastDue:
        return 'past_due';
    }
  }
}

/// One fee record per student per month.
///
/// [tenantId] is the multi-tenant owner (public.tenants) — required.
///
/// Money (Wave H, Code N4): stored as integer paisa
/// ([amountDuePaisa]/[amountPaidPaisa]) so status/remaining
/// arithmetic is exact at the exact-payment boundary — double
/// rupees drifted (e.g. 0.1-style sums) and could flip paid/partial.
/// Rupees exist ONLY at the boundaries: the constructor parameters,
/// the [amountDue]/[amountPaid]/[remaining] display getters, and
/// [toJson] (DB NUMERIC(14,2) rupees, unchanged on the wire).
class Fee {
  final String id;
  final String tenantId;
  final String studentId;
  final String studentName; // joined from students
  final String studentClass; // joined from students → classes
  final String month; // 'YYYY-MM'
  final int amountDuePaisa;
  final int amountPaidPaisa;
  final String dueDate; // ISO date 'YYYY-MM-DD'
  final String? paidDate;

  /// Derived client-side (live public.fees has NO status column —
  /// 082 lesson): remaining <= 0 paid; else past due_date pastDue;
  /// else part-paid partial; else pending. A server 'status' key,
  /// when present, is honoured.
  final FeeStatus status;

  Fee({
    required this.id,
    required this.tenantId,
    required this.studentId,
    required this.studentName,
    required this.studentClass,
    required this.month,
    required double amountDue,
    required double amountPaid,
    required this.dueDate,
    this.paidDate,
    required this.status,
  })  : amountDuePaisa = (amountDue * 100).round(),
        amountPaidPaisa = (amountPaid * 100).round();

  /// Paisa-exact constructor (parsing/internal arithmetic).
  const Fee.paisa({
    required this.id,
    required this.tenantId,
    required this.studentId,
    required this.studentName,
    required this.studentClass,
    required this.month,
    required this.amountDuePaisa,
    required this.amountPaidPaisa,
    required this.dueDate,
    this.paidDate,
    required this.status,
  });

  /// Rupees for display/wire only — never compare or sum these.
  double get amountDue => amountDuePaisa / 100;
  double get amountPaid => amountPaidPaisa / 100;

  int get remainingPaisa => amountDuePaisa - amountPaidPaisa;
  double get remaining => remainingPaisa / 100;

  factory Fee.fromJson(Map<String, dynamic> json) {
    final student = json['students'];
    final classes = student is Map ? student['classes'] : null;
    final amountDuePaisa = jsonPaisa(json['amount_due']);
    final amountPaidPaisa = jsonPaisa(json['amount_paid']);
    final dueDate = jsonString(json['due_date']);
    final serverStatus = jsonStringOrNull(json['status']);
    return Fee.paisa(
      id: jsonString(json['id']),
      tenantId: jsonString(json['tenant_id'] ?? json['madrasa_id']),
      studentId: jsonString(json['student_id']),
      studentName: student is Map ? jsonString(student['name']) : '',
      studentClass: classes is Map ? jsonString(classes['name']) : '',
      month: jsonString(json['month']),
      amountDuePaisa: amountDuePaisa,
      amountPaidPaisa: amountPaidPaisa,
      dueDate: dueDate,
      paidDate: jsonStringOrNull(json['paid_date']),
      status: serverStatus != null
          ? FeeStatusX.fromString(serverStatus)
          : deriveStatusPaisa(
              amountDuePaisa: amountDuePaisa,
              amountPaidPaisa: amountPaidPaisa,
              dueDate: dueDate,
            ),
    );
  }

  /// 082 SQL semantics, client twin. Rupees boundary: converts to
  /// paisa first, so the exact-payment comparison is integer-exact.
  static FeeStatus deriveStatus({
    required double amountDue,
    required double amountPaid,
    required String dueDate,
    DateTime? today,
  }) =>
      deriveStatusPaisa(
        amountDuePaisa: (amountDue * 100).round(),
        amountPaidPaisa: (amountPaid * 100).round(),
        dueDate: dueDate,
        today: today,
      );

  static FeeStatus deriveStatusPaisa({
    required int amountDuePaisa,
    required int amountPaidPaisa,
    required String dueDate,
    DateTime? today,
  }) {
    if (amountPaidPaisa >= amountDuePaisa) return FeeStatus.paid;
    final due = DateTime.tryParse(dueDate);
    final now = today ?? DateTime.now();
    if (due != null &&
        DateTime(due.year, due.month, due.day)
            .isBefore(DateTime(now.year, now.month, now.day))) {
      return FeeStatus.pastDue;
    }
    if (amountPaidPaisa > 0) return FeeStatus.partial;
    return FeeStatus.pending;
  }

  /// For INSERT/UPDATE — only writable columns.
  Map<String, dynamic> toJson() => {
        'tenant_id': tenantId,
        'student_id': studentId,
        'month': month,
        // Wire boundary: DB stores NUMERIC rupees (unchanged).
        'amount_due': amountDuePaisa / 100,
        'amount_paid': amountPaidPaisa / 100,
        'due_date': dueDate,
        'paid_date': paidDate,
      };

  Fee copyWith({double? amountPaid, String? paidDate, FeeStatus? status}) {
    return Fee.paisa(
      id: id,
      tenantId: tenantId,
      studentId: studentId,
      studentName: studentName,
      studentClass: studentClass,
      month: month,
      amountDuePaisa: amountDuePaisa,
      amountPaidPaisa:
          amountPaid == null ? amountPaidPaisa : (amountPaid * 100).round(),
      dueDate: dueDate,
      paidDate: paidDate ?? this.paidDate,
      status: status ?? this.status,
    );
  }
}
