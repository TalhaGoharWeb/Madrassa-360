part of 'finance.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from finance.dart; behaviour unchanged.

// ─────────────────────────────────────────────
// Account (chart of accounts)
// ─────────────────────────────────────────────

class Account {
  final String? id;
  final String tenantId;
  final String code;
  final String name;
  final String? nameUrdu;
  final AccountType accountType;
  final String? parentId;
  final bool isActive;
  final int openingBalance;
  final String? createdBy;
  final String? updatedBy;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const Account({
    this.id,
    required this.tenantId,
    required this.code,
    required this.name,
    this.nameUrdu,
    this.accountType = AccountType.asset,
    this.parentId,
    this.isActive = true,
    this.openingBalance = 0,
    this.createdBy,
    this.updatedBy,
    this.createdAt,
    this.updatedAt,
  });

  factory Account.fromJson(Map<String, dynamic> j) => Account(
        id: _s(j['id']),
        tenantId: (_s(j['tenant_id']) ?? ''),
        code: (_s(j['code']) ?? ''),
        name: (_s(j['name']) ?? ''),
        nameUrdu: _s(j['name_urdu']),
        accountType: AccountType.fromDb(_s(j['account_type'])),
        parentId: _s(j['parent_id']),
        isActive: (j['is_active'] as bool?) ?? true,
        openingBalance: _paisa(j['opening_balance']),
        createdBy: _s(j['created_by']),
        updatedBy: _s(j['updated_by']),
        createdAt: _dt(j['created_at']),
        updatedAt: _dt(j['updated_at']),
      );

  Map<String, dynamic> toJson() => _clean({
        'id': id,
        'tenant_id': tenantId,
        'code': code,
        'name': name,
        'name_urdu': nameUrdu,
        'account_type': accountType.dbValue,
        'parent_id': parentId,
        'is_active': isActive,
        'opening_balance': _rs(openingBalance),
        'created_by': createdBy,
        'updated_by': updatedBy,
      });
}

// ─────────────────────────────────────────────
// LedgerTransaction (canonical ledger: public.transactions)
// ─────────────────────────────────────────────

class LedgerTransaction {
  final String? id;
  final String tenantId;
  final DateTime entryDate;
  final LedgerKind kind;
  final TransactionCategory category;
  final int amount;
  final String? accountId;
  final String? description;
  final String? referenceType;
  final String? referenceId;
  final DocStatus status;
  final DateTime? postedAt;
  final String? createdBy;
  final String? approvedBy;
  final String? updatedBy;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const LedgerTransaction({
    this.id,
    required this.tenantId,
    required this.entryDate,
    required this.kind,
    this.category = TransactionCategory.other,
    required this.amount,
    this.accountId,
    this.description,
    this.referenceType,
    this.referenceId,
    this.status = DocStatus.draft,
    this.postedAt,
    this.createdBy,
    this.approvedBy,
    this.updatedBy,
    this.createdAt,
    this.updatedAt,
  });

  bool get isIncome => kind.isIncome;

  factory LedgerTransaction.fromJson(Map<String, dynamic> j) =>
      LedgerTransaction(
        id: _s(j['id']),
        tenantId: (_s(j['tenant_id']) ?? ''),
        entryDate: _dt(j['entry_date']) ?? DateTime.now(),
        kind: LedgerKind.fromDb(_s(j['kind'])),
        category: TransactionCategory.fromDb(_s(j['category'])),
        amount: _paisa(j['amount']),
        accountId: _s(j['account_id']),
        description: _s(j['description']),
        referenceType: _s(j['reference_type']),
        referenceId: _s(j['reference_id']),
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
        'entry_date': entryDate.toIso8601String().substring(0, 10),
        'kind': kind.dbValue,
        'category': category.dbValue,
        'amount': _rs(amount),
        'account_id': accountId,
        'description': description,
        'reference_type': referenceType,
        'reference_id': referenceId,
        'status': status.dbValue,
        'created_by': createdBy,
        'approved_by': approvedBy,
        'updated_by': updatedBy,
      });
}
