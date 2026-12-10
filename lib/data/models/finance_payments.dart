part of 'finance.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from finance.dart; behaviour unchanged.

// ─────────────────────────────────────────────
// Payment / PaymentAllocation
// ─────────────────────────────────────────────

class Payment {
  final String? id;
  final String tenantId;
  final String? studentId;
  final String? studentName; // joined
  final String? invoiceId;
  final String? accountId;
  final int amount;
  final DateTime paymentDate;
  final PaymentMethod method;
  final String? receiptNumber;
  final DocStatus status;
  final DateTime? postedAt;
  final String? notes;
  final String? createdBy;
  final String? updatedBy;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const Payment({
    this.id,
    required this.tenantId,
    this.studentId,
    this.studentName,
    this.invoiceId,
    this.accountId,
    required this.amount,
    required this.paymentDate,
    this.method = PaymentMethod.cash,
    this.receiptNumber,
    this.status = DocStatus.draft,
    this.postedAt,
    this.notes,
    this.createdBy,
    this.updatedBy,
    this.createdAt,
    this.updatedAt,
  });

  factory Payment.fromJson(Map<String, dynamic> j) {
    final student = j['students'] as Map<String, dynamic>?;
    return Payment(
      id: _s(j['id']),
      tenantId: (_s(j['tenant_id']) ?? ''),
      studentId: _s(j['student_id']),
      studentName:
          student != null ? _s(student['name']) : _s(j['student_name']),
      invoiceId: _s(j['invoice_id']),
      accountId: _s(j['account_id']),
      amount: _paisa(j['amount']),
      paymentDate: _dt(j['payment_date']) ?? DateTime.now(),
      method: PaymentMethod.fromDb(_s(j['method'])),
      receiptNumber: _s(j['receipt_number']),
      status: DocStatus.fromDb(_s(j['status'])),
      postedAt: _dt(j['posted_at']),
      notes: _s(j['notes']),
      createdBy: _s(j['created_by']),
      updatedBy: _s(j['updated_by']),
      createdAt: _dt(j['created_at']),
      updatedAt: _dt(j['updated_at']),
    );
  }

  Map<String, dynamic> toJson() => _clean({
        'id': id,
        'tenant_id': tenantId,
        'student_id': studentId,
        'invoice_id': invoiceId,
        'account_id': accountId,
        'amount': _rs(amount),
        'payment_date': paymentDate.toIso8601String().substring(0, 10),
        'method': method.dbValue,
        'receipt_number': receiptNumber,
        'status': status.dbValue,
        'notes': notes,
        'created_by': createdBy,
        'updated_by': updatedBy,
      });
}

class PaymentAllocation {
  final String? id;
  final String tenantId;
  final String paymentId;
  final String invoiceId;
  final int amount;
  final DateTime? createdAt;

  const PaymentAllocation({
    this.id,
    required this.tenantId,
    required this.paymentId,
    required this.invoiceId,
    required this.amount,
    this.createdAt,
  });

  factory PaymentAllocation.fromJson(Map<String, dynamic> j) =>
      PaymentAllocation(
        id: _s(j['id']),
        tenantId: (_s(j['tenant_id']) ?? ''),
        paymentId: (_s(j['payment_id']) ?? ''),
        invoiceId: (_s(j['invoice_id']) ?? ''),
        amount: _paisa(j['amount']),
        createdAt: _dt(j['created_at']),
      );

  Map<String, dynamic> toJson() => _clean({
        'id': id,
        'tenant_id': tenantId,
        'payment_id': paymentId,
        'invoice_id': invoiceId,
        'amount': _rs(amount),
      });
}

// ─────────────────────────────────────────────
// Refund / Discount / Scholarship
// ─────────────────────────────────────────────

class Refund {
  final String? id;
  final String tenantId;
  final String paymentId;
  final String? studentId;
  final int amount;
  final String reason;
  final DateTime refundDate;
  final DocStatus status;
  final DateTime? postedAt;
  final String? createdBy;
  final String? approvedBy;
  final String? updatedBy;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const Refund({
    this.id,
    required this.tenantId,
    required this.paymentId,
    this.studentId,
    required this.amount,
    required this.reason,
    required this.refundDate,
    this.status = DocStatus.draft,
    this.postedAt,
    this.createdBy,
    this.approvedBy,
    this.updatedBy,
    this.createdAt,
    this.updatedAt,
  });

  factory Refund.fromJson(Map<String, dynamic> j) => Refund(
        id: _s(j['id']),
        tenantId: (_s(j['tenant_id']) ?? ''),
        paymentId: (_s(j['payment_id']) ?? ''),
        studentId: _s(j['student_id']),
        amount: _paisa(j['amount']),
        reason: (_s(j['reason']) ?? ''),
        refundDate: _dt(j['refund_date']) ?? DateTime.now(),
        status: DocStatus.fromDb(_s(j['status'])),
        postedAt: _dt(j['posted_at']),
        createdBy: _s(j['created_by']),
        approvedBy: _s(j['approved_by']),
        updatedBy: _s(j['updated_by']),
        createdAt: _dt(j['created_at']),
        updatedAt: _dt(j['updated_at']),
      );

  Map<String, dynamic> toJson() => _clean({
        'id': id,
        'tenant_id': tenantId,
        'payment_id': paymentId,
        'student_id': studentId,
        'amount': _rs(amount),
        'reason': reason,
        'refund_date': refundDate.toIso8601String().substring(0, 10),
        'status': status.dbValue,
        'created_by': createdBy,
        'approved_by': approvedBy,
        'updated_by': updatedBy,
      });
}

class Discount {
  final String? id;
  final String tenantId;
  final String? studentId;
  final String? invoiceId;
  final DiscountKind discountType;

  /// Dual-purpose by [discountType] — rupees when fixed, PERCENT when
  /// percentage (server-side `finance_recalc_invoice` computes
  /// `subtotal * value / 100` for percentage rows). It cannot be integer
  /// paisa without splitting the column, so it deliberately stays double
  /// (REG-P2-022 documented exception — not a money field when percentage).
  final double value;
  final String? reason;
  final DiscountStatus status;
  final DateTime? appliedAt;
  final String? createdBy;
  final String? approvedBy;
  final String? updatedBy;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const Discount({
    this.id,
    required this.tenantId,
    this.studentId,
    this.invoiceId,
    this.discountType = DiscountKind.fixed,
    required this.value,
    this.reason,
    this.status = DiscountStatus.draft,
    this.appliedAt,
    this.createdBy,
    this.approvedBy,
    this.updatedBy,
    this.createdAt,
    this.updatedAt,
  });

  factory Discount.fromJson(Map<String, dynamic> j) => Discount(
        id: _s(j['id']),
        tenantId: (_s(j['tenant_id']) ?? ''),
        studentId: _s(j['student_id']),
        invoiceId: _s(j['invoice_id']),
        discountType: DiscountKind.fromDb(_s(j['discount_type'])),
        value: _d(j['value']),
        reason: _s(j['reason']),
        status: DiscountStatus.fromDb(_s(j['status'])),
        appliedAt: _dt(j['applied_at']),
        createdBy: _s(j['created_by']),
        approvedBy: _s(j['approved_by']),
        updatedBy: _s(j['updated_by']),
        createdAt: _dt(j['created_at']),
        updatedAt: _dt(j['updated_at']),
      );

  Map<String, dynamic> toJson() => _clean({
        'id': id,
        'tenant_id': tenantId,
        'student_id': studentId,
        'invoice_id': invoiceId,
        'discount_type': discountType.dbValue,
        'value': value,
        'reason': reason,
        'status': status.dbValue,
        'created_by': createdBy,
        'approved_by': approvedBy,
        'updated_by': updatedBy,
      });
}

class Scholarship {
  final String? id;
  final String tenantId;
  final String studentId;
  final String? studentName; // joined
  final String name;

  /// A percent (e.g. 50 = 50% off), not money — deliberately stays
  /// double (REG-P2-022 documented exception).
  final double discountPercent;
  final DateTime startDate;
  final DateTime? endDate;
  final ScholarshipStatus status;
  final String? createdBy;
  final String? approvedBy;
  final String? updatedBy;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const Scholarship({
    this.id,
    required this.tenantId,
    required this.studentId,
    this.studentName,
    required this.name,
    required this.discountPercent,
    required this.startDate,
    this.endDate,
    this.status = ScholarshipStatus.active,
    this.createdBy,
    this.approvedBy,
    this.updatedBy,
    this.createdAt,
    this.updatedAt,
  });

  factory Scholarship.fromJson(Map<String, dynamic> j) {
    final student = j['students'] as Map<String, dynamic>?;
    return Scholarship(
      id: _s(j['id']),
      tenantId: (_s(j['tenant_id']) ?? ''),
      studentId: (_s(j['student_id']) ?? ''),
      studentName: student != null ? _s(student['name']) : null,
      name: (_s(j['name']) ?? ''),
      discountPercent: _d(j['discount_percent']),
      startDate: _dt(j['start_date']) ?? DateTime.now(),
      endDate: _dt(j['end_date']),
      status: ScholarshipStatus.fromDb(_s(j['status'])),
      createdBy: _s(j['created_by']),
      approvedBy: _s(j['approved_by']),
      updatedBy: _s(j['updated_by']),
      createdAt: _dt(j['created_at']),
      updatedAt: _dt(j['updated_at']),
    );
  }

  Map<String, dynamic> toJson() => _clean({
        'id': id,
        'tenant_id': tenantId,
        'student_id': studentId,
        'name': name,
        'discount_percent': discountPercent,
        'start_date': startDate.toIso8601String().substring(0, 10),
        'end_date': endDate?.toIso8601String().substring(0, 10),
        'status': status.dbValue,
        'created_by': createdBy,
        'approved_by': approvedBy,
        'updated_by': updatedBy,
      });
}
