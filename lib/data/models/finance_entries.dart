part of 'finance.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from finance.dart; behaviour unchanged.

// ─────────────────────────────────────────────
// IncomeEntry / ExpenseEntry
// ─────────────────────────────────────────────

class IncomeEntry {
  final String? id;
  final String tenantId;
  final TransactionCategory sourceType;
  final String? donorName;
  final int amount;
  final String? accountId;
  final DateTime receivedDate;
  final String? receiptNumber;
  final String? description;
  final DocStatus status;
  final DateTime? postedAt;
  final String? createdBy;
  final String? approvedBy;
  final String? updatedBy;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const IncomeEntry({
    this.id,
    required this.tenantId,
    this.sourceType = TransactionCategory.donation,
    this.donorName,
    required this.amount,
    this.accountId,
    required this.receivedDate,
    this.receiptNumber,
    this.description,
    this.status = DocStatus.draft,
    this.postedAt,
    this.createdBy,
    this.approvedBy,
    this.updatedBy,
    this.createdAt,
    this.updatedAt,
  });

  factory IncomeEntry.fromJson(Map<String, dynamic> j) => IncomeEntry(
        id: _s(j['id']),
        tenantId: (_s(j['tenant_id']) ?? ''),
        sourceType: TransactionCategory.fromDb(_s(j['source_type'])),
        donorName: _s(j['donor_name']),
        amount: _paisa(j['amount']),
        accountId: _s(j['account_id']),
        receivedDate: _dt(j['received_date']) ?? DateTime.now(),
        receiptNumber: _s(j['receipt_number']),
        description: _s(j['description']),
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
        'source_type': sourceType.dbValue,
        'donor_name': donorName,
        'amount': _rs(amount),
        'account_id': accountId,
        'received_date': receivedDate.toIso8601String().substring(0, 10),
        'receipt_number': receiptNumber,
        'description': description,
        'status': status.dbValue,
        'created_by': createdBy,
        'approved_by': approvedBy,
        'updated_by': updatedBy,
      });
}

class ExpenseEntry {
  final String? id;
  final String tenantId;
  final String category;
  final String? recipient;
  final int amount;
  final String? accountId;
  final DateTime expenseDate;
  final String? receiptUrl;
  final String? description;
  final DocStatus status;
  final DateTime? postedAt;
  final String? createdBy;
  final String? approvedBy;
  final String? updatedBy;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const ExpenseEntry({
    this.id,
    required this.tenantId,
    required this.category,
    this.recipient,
    required this.amount,
    this.accountId,
    required this.expenseDate,
    this.receiptUrl,
    this.description,
    this.status = DocStatus.draft,
    this.postedAt,
    this.createdBy,
    this.approvedBy,
    this.updatedBy,
    this.createdAt,
    this.updatedAt,
  });

  factory ExpenseEntry.fromJson(Map<String, dynamic> j) => ExpenseEntry(
        id: _s(j['id']),
        tenantId: (_s(j['tenant_id']) ?? ''),
        category: (_s(j['category']) ?? ''),
        recipient: _s(j['recipient']),
        amount: _paisa(j['amount']),
        accountId: _s(j['account_id']),
        expenseDate: _dt(j['expense_date']) ?? DateTime.now(),
        receiptUrl: _s(j['receipt_url']),
        description: _s(j['description']),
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
        'category': category,
        'recipient': recipient,
        'amount': _rs(amount),
        'account_id': accountId,
        'expense_date': expenseDate.toIso8601String().substring(0, 10),
        'receipt_url': receiptUrl,
        'description': description,
        'status': status.dbValue,
        'created_by': createdBy,
        'approved_by': approvedBy,
        'updated_by': updatedBy,
      });
}
