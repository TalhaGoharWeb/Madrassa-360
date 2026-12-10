part of 'finance.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from finance.dart; behaviour unchanged.

// ─────────────────────────────────────────────
// FeeStructure / FeeItem
// ─────────────────────────────────────────────

class FeeStructure {
  final String? id;
  final String tenantId;
  final String name;
  final String? nameUrdu;
  final String? darjaId;
  final String academicYear;
  final bool isActive;
  final String? createdBy;
  final String? updatedBy;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const FeeStructure({
    this.id,
    required this.tenantId,
    required this.name,
    this.nameUrdu,
    this.darjaId,
    required this.academicYear,
    this.isActive = true,
    this.createdBy,
    this.updatedBy,
    this.createdAt,
    this.updatedAt,
  });

  factory FeeStructure.fromJson(Map<String, dynamic> j) => FeeStructure(
        id: _s(j['id']),
        tenantId: (_s(j['tenant_id']) ?? ''),
        name: (_s(j['name']) ?? ''),
        nameUrdu: _s(j['name_urdu']),
        darjaId: _s(j['darja_id']),
        academicYear: (_s(j['academic_year']) ?? ''),
        isActive: (j['is_active'] as bool?) ?? true,
        createdBy: _s(j['created_by']),
        updatedBy: _s(j['updated_by']),
        createdAt: _dt(j['created_at']),
        updatedAt: _dt(j['updated_at']),
      );

  Map<String, dynamic> toJson() => _clean({
        'id': id,
        'tenant_id': tenantId,
        'name': name,
        'name_urdu': nameUrdu,
        'darja_id': darjaId,
        'academic_year': academicYear,
        'is_active': isActive,
        'created_by': createdBy,
        'updated_by': updatedBy,
      });
}

class FeeItem {
  final String? id;
  final String tenantId;
  final String feeStructureId;
  final String name;
  final String? nameUrdu;
  final int amount;
  final FeeFrequency frequency;
  final bool isActive;
  final String? createdBy;
  final String? updatedBy;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const FeeItem({
    this.id,
    required this.tenantId,
    required this.feeStructureId,
    required this.name,
    this.nameUrdu,
    required this.amount,
    this.frequency = FeeFrequency.monthly,
    this.isActive = true,
    this.createdBy,
    this.updatedBy,
    this.createdAt,
    this.updatedAt,
  });

  factory FeeItem.fromJson(Map<String, dynamic> j) => FeeItem(
        id: _s(j['id']),
        tenantId: (_s(j['tenant_id']) ?? ''),
        feeStructureId: (_s(j['fee_structure_id']) ?? ''),
        name: (_s(j['name']) ?? ''),
        nameUrdu: _s(j['name_urdu']),
        amount: _paisa(j['amount']),
        frequency: FeeFrequency.fromDb(_s(j['frequency'])),
        isActive: (j['is_active'] as bool?) ?? true,
        createdBy: _s(j['created_by']),
        updatedBy: _s(j['updated_by']),
        createdAt: _dt(j['created_at']),
        updatedAt: _dt(j['updated_at']),
      );

  Map<String, dynamic> toJson() => _clean({
        'id': id,
        'tenant_id': tenantId,
        'fee_structure_id': feeStructureId,
        'name': name,
        'name_urdu': nameUrdu,
        'amount': _rs(amount),
        'frequency': frequency.dbValue,
        'is_active': isActive,
        'created_by': createdBy,
        'updated_by': updatedBy,
      });
}

// ─────────────────────────────────────────────
// Invoice / InvoiceItem
// ─────────────────────────────────────────────

class Invoice {
  final String? id;
  final String tenantId;
  final String studentId;
  final String? studentName; // joined
  final String? feeStructureId;
  final String? invoiceNumber;
  final String? billingMonth;
  final DateTime issueDate;
  final DateTime dueDate;
  final int subtotal;
  final int discountTotal;
  final int taxTotal;
  final int total;
  final int amountPaid;
  final int balanceDue;
  final InvoiceStatus status;
  final String? reversedById;
  final String? notes;
  final String? createdBy;
  final String? approvedBy;
  final String? updatedBy;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const Invoice({
    this.id,
    required this.tenantId,
    required this.studentId,
    this.studentName,
    this.feeStructureId,
    this.invoiceNumber,
    this.billingMonth,
    required this.issueDate,
    required this.dueDate,
    this.subtotal = 0,
    this.discountTotal = 0,
    this.taxTotal = 0,
    this.total = 0,
    this.amountPaid = 0,
    this.balanceDue = 0,
    this.status = InvoiceStatus.draft,
    this.reversedById,
    this.notes,
    this.createdBy,
    this.approvedBy,
    this.updatedBy,
    this.createdAt,
    this.updatedAt,
  });

  factory Invoice.fromJson(Map<String, dynamic> j) {
    final student = j['students'] as Map<String, dynamic>?;
    return Invoice(
      id: _s(j['id']),
      tenantId: (_s(j['tenant_id']) ?? ''),
      studentId: (_s(j['student_id']) ?? ''),
      studentName:
          student != null ? _s(student['name']) : _s(j['student_name']),
      feeStructureId: _s(j['fee_structure_id']),
      invoiceNumber: _s(j['invoice_number']),
      billingMonth: _s(j['billing_month']),
      issueDate: _dt(j['issue_date']) ?? DateTime.now(),
      dueDate: _dt(j['due_date']) ?? DateTime.now(),
      subtotal: _paisa(j['subtotal']),
      discountTotal: _paisa(j['discount_total']),
      taxTotal: _paisa(j['tax_total']),
      total: _paisa(j['total']),
      amountPaid: _paisa(j['amount_paid']),
      balanceDue: _paisa(j['balance_due']),
      status: InvoiceStatus.fromDb(_s(j['status'])),
      reversedById: _s(j['reversed_by_id']),
      notes: _s(j['notes']),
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
        'fee_structure_id': feeStructureId,
        'invoice_number': invoiceNumber,
        'billing_month': billingMonth,
        'issue_date': issueDate.toIso8601String().substring(0, 10),
        'due_date': dueDate.toIso8601String().substring(0, 10),
        'tax_total': _rs(taxTotal),
        'status': status.dbValue,
        'notes': notes,
        'created_by': createdBy,
        'approved_by': approvedBy,
        'updated_by': updatedBy,
      });
}

class InvoiceItem {
  final String? id;
  final String tenantId;

  /// Null until the invoice exists: the UI builds items WITHOUT an
  /// invoice id (REG-P3-038 — no placeholder `''`), and the repository
  /// stamps the real invoice id when it creates the invoice (locally
  /// in the atomic transaction, or server-side in `finance_create_invoice`
  /// / 056). Never construct an item with a fake id.
  final String? invoiceId;
  final String? feeItemId;
  final String description;

  /// Count, not money (e.g. 1.5 units) — deliberately stays double
  /// (REG-P2-022: only money fields migrate to integer paisa).
  final double quantity;
  final int unitAmount;
  final int lineTotal;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const InvoiceItem({
    this.id,
    required this.tenantId,
    this.invoiceId,
    this.feeItemId,
    required this.description,
    this.quantity = 1,
    required this.unitAmount,
    this.lineTotal = 0,
    this.createdAt,
    this.updatedAt,
  });

  factory InvoiceItem.fromJson(Map<String, dynamic> j) => InvoiceItem(
        id: _s(j['id']),
        tenantId: (_s(j['tenant_id']) ?? ''),
        invoiceId: _s(j['invoice_id']),
        feeItemId: _s(j['fee_item_id']),
        description: (_s(j['description']) ?? ''),
        quantity: _d(j['quantity']),
        unitAmount: _paisa(j['unit_amount']),
        lineTotal: _paisa(j['line_total']),
        createdAt: _dt(j['created_at']),
        updatedAt: _dt(j['updated_at']),
      );

  Map<String, dynamic> toJson() => _clean({
        'id': id,
        'tenant_id': tenantId,
        'invoice_id': invoiceId,
        'fee_item_id': feeItemId,
        'description': description,
        'quantity': quantity,
        'unit_amount': _rs(unitAmount),
      });
}
