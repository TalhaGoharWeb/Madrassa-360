part of 'finance.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from finance.dart; behaviour unchanged.

// ─────────────────────────────────────────────
// Enums (dbValue matches the SQL CHECK constraints)
// ─────────────────────────────────────────────

enum LedgerKind {
  income,
  expense,
  transfer;

  static LedgerKind fromDb(String? v) => LedgerKind.values
      .firstWhere((e) => e.name == v, orElse: () => LedgerKind.expense);
}

extension LedgerKindX on LedgerKind {
  String get dbValue => name;
  String get urduLabel {
    switch (this) {
      case LedgerKind.income:
        return 'آمدن';
      case LedgerKind.expense:
        return 'اخراجات';
      case LedgerKind.transfer:
        return 'منتقلی';
    }
  }

  bool get isIncome => this == LedgerKind.income;
}

enum TransactionCategory {
  donation,
  zakat,
  sadqa,
  fitrana,
  construction,
  salary,
  fee,
  refund,
  other,
  ;

  static TransactionCategory fromDb(String? v) => TransactionCategory.values
      .firstWhere((e) => e.name == v, orElse: () => TransactionCategory.other);
}

extension TransactionCategoryX on TransactionCategory {
  String get dbValue => name;
  String get urduLabel {
    switch (this) {
      case TransactionCategory.donation:
        return 'عطیہ';
      case TransactionCategory.zakat:
        return 'زکوٰۃ';
      case TransactionCategory.sadqa:
        return 'صدقہ';
      case TransactionCategory.fitrana:
        return 'فطرہ';
      case TransactionCategory.construction:
        return 'تعمیر';
      case TransactionCategory.salary:
        return 'تنخواہ';
      case TransactionCategory.fee:
        return 'فیس';
      case TransactionCategory.refund:
        return 'واپسی';
      case TransactionCategory.other:
        return 'دیگر';
    }
  }
}

enum PaymentMethod {
  cash,
  bankTransfer,
  jazzcash,
  easypaisa,
  cheque,
  other;

  static PaymentMethod fromDb(String? v) {
    switch (v) {
      case 'cash':
        return PaymentMethod.cash;
      case 'bank_transfer':
        return PaymentMethod.bankTransfer;
      case 'jazzcash':
        return PaymentMethod.jazzcash;
      case 'easypaisa':
        return PaymentMethod.easypaisa;
      case 'cheque':
        return PaymentMethod.cheque;
      default:
        return PaymentMethod.other;
    }
  }
}

extension PaymentMethodX on PaymentMethod {
  String get dbValue {
    switch (this) {
      case PaymentMethod.bankTransfer:
        return 'bank_transfer';
      default:
        return name;
    }
  }

  String get urduLabel {
    switch (this) {
      case PaymentMethod.cash:
        return 'نقد';
      case PaymentMethod.bankTransfer:
        return 'بینک ٹرانسفر';
      case PaymentMethod.jazzcash:
        return 'جاز کیش';
      case PaymentMethod.easypaisa:
        return 'ایزی پیسہ';
      case PaymentMethod.cheque:
        return 'چیک';
      case PaymentMethod.other:
        return 'دیگر';
    }
  }
}

/// Lifecycle of a financial document. Posted/void rows are IMMUTABLE
/// (DB-enforced); corrections happen via reversal entries.
enum DocStatus {
  draft,
  approved,
  posted,
  voided;

  static DocStatus fromDb(String? v) => DocStatus.values
      .firstWhere((e) => e.dbValue == v, orElse: () => DocStatus.draft);
}

extension DocStatusX on DocStatus {
  String get dbValue => this == DocStatus.voided ? 'void' : name;
  String get urduLabel {
    switch (this) {
      case DocStatus.draft:
        return 'مسودہ';
      case DocStatus.approved:
        return 'منظور شدہ';
      case DocStatus.posted:
        return 'حتمی';
      case DocStatus.voided:
        return 'منسوخ';
    }
  }

  bool get isFinal => this == DocStatus.posted || this == DocStatus.voided;
}

enum InvoiceStatus {
  draft,
  issued,
  partiallyPaid,
  paid,
  overdue,
  cancelled,
  voided,
  ;

  static InvoiceStatus fromDb(String? v) {
    switch (v) {
      case 'partially_paid':
        return InvoiceStatus.partiallyPaid;
      case 'draft':
        return InvoiceStatus.draft;
      case 'issued':
        return InvoiceStatus.issued;
      case 'paid':
        return InvoiceStatus.paid;
      case 'overdue':
        return InvoiceStatus.overdue;
      case 'cancelled':
        return InvoiceStatus.cancelled;
      case 'void':
        return InvoiceStatus.voided;
      default:
        return InvoiceStatus.draft;
    }
  }
}

extension InvoiceStatusX on InvoiceStatus {
  String get dbValue {
    switch (this) {
      case InvoiceStatus.partiallyPaid:
        return 'partially_paid';
      case InvoiceStatus.voided:
        return 'void';
      default:
        return name;
    }
  }

  String get urduLabel {
    switch (this) {
      case InvoiceStatus.draft:
        return 'مسودہ';
      case InvoiceStatus.issued:
        return 'جاری';
      case InvoiceStatus.partiallyPaid:
        return 'جزوی ادا';
      case InvoiceStatus.paid:
        return 'ادا شدہ';
      case InvoiceStatus.overdue:
        return 'واجب الادا';
      case InvoiceStatus.cancelled:
        return 'منسوخ';
      case InvoiceStatus.voided:
        return 'کالعدم';
    }
  }

  bool get isFinal =>
      this == InvoiceStatus.paid ||
      this == InvoiceStatus.cancelled ||
      this == InvoiceStatus.voided;
}

enum DiscountKind {
  percentage,
  fixed;

  static DiscountKind fromDb(String? v) => DiscountKind.values
      .firstWhere((e) => e.name == v, orElse: () => DiscountKind.fixed);
}

extension DiscountKindX on DiscountKind {
  String get dbValue => name;
  String get urduLabel =>
      this == DiscountKind.percentage ? 'فیصد' : 'مقررہ رقم';
}

enum DiscountStatus {
  draft,
  applied,
  voided;

  static DiscountStatus fromDb(String? v) => DiscountStatus.values
      .firstWhere((e) => e.name == v, orElse: () => DiscountStatus.draft);
}

extension DiscountStatusX on DiscountStatus {
  String get dbValue => this == DiscountStatus.voided ? 'void' : name;
}

enum ScholarshipStatus {
  active,
  expired,
  revoked;

  static ScholarshipStatus fromDb(String? v) => ScholarshipStatus.values
      .firstWhere((e) => e.name == v, orElse: () => ScholarshipStatus.active);
}

extension ScholarshipStatusX on ScholarshipStatus {
  String get dbValue => name;
  String get urduLabel {
    switch (this) {
      case ScholarshipStatus.active:
        return 'فعال';
      case ScholarshipStatus.expired:
        return 'ختم شدہ';
      case ScholarshipStatus.revoked:
        return 'واپس شدہ';
    }
  }
}

enum AccountType {
  asset,
  liability,
  equity,
  income,
  expense;

  static AccountType fromDb(String? v) => AccountType.values
      .firstWhere((e) => e.name == v, orElse: () => AccountType.asset);
}

extension AccountTypeX on AccountType {
  String get dbValue => name;
  String get urduLabel {
    switch (this) {
      case AccountType.asset:
        return 'اثاثہ';
      case AccountType.liability:
        return 'ذمہ داری';
      case AccountType.equity:
        return 'سرمایہ';
      case AccountType.income:
        return 'آمدن';
      case AccountType.expense:
        return 'اخراجات';
    }
  }
}

enum FeeFrequency {
  monthly,
  quarterly,
  annual,
  oneTime;

  static FeeFrequency fromDb(String? v) {
    switch (v) {
      case 'monthly':
        return FeeFrequency.monthly;
      case 'quarterly':
        return FeeFrequency.quarterly;
      case 'annual':
        return FeeFrequency.annual;
      default:
        return FeeFrequency.oneTime;
    }
  }
}

extension FeeFrequencyX on FeeFrequency {
  String get dbValue => this == FeeFrequency.oneTime ? 'one_time' : name;
  String get urduLabel {
    switch (this) {
      case FeeFrequency.monthly:
        return 'ماہانہ';
      case FeeFrequency.quarterly:
        return 'سہ ماہی';
      case FeeFrequency.annual:
        return 'سالانہ';
      case FeeFrequency.oneTime:
        return 'یک مشت';
    }
  }
}
