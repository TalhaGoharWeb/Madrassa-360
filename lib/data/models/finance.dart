/// مالیاتی ماڈلز — Phase 4 finance rebuild (014_finance.sql)
/// Invoice → payment → receipt → ledger flow against the new tables.
/// Legacy `FinanceTransaction`/`TransactionType` (flat finance_transactions
/// log) are replaced: new writes go to invoices/payments/income/expenses
/// and the canonical `transactions` ledger.

/// Money is integer paisa end-to-end (REG-P2-022). The DB stores
/// NUMERIC(14,2) rupees, so the boundary converts: [_paisa] reads a
/// NUMERIC rupees value as int paisa, [_rs] writes int paisa back as a
/// rupees number. Never do money math in doubles.
/// [_d] is kept ONLY for non-money doubles: [InvoiceItem.quantity]
/// (a count, e.g. 1.5 units), [Discount.value] (rupees when fixed,
/// percent when percentage — see below) and
/// [Scholarship.discountPercent] (a percent, not money).
part 'finance_enums.dart';
part 'finance_accounts.dart';
part 'finance_entries.dart';
part 'finance_fees.dart';
part 'finance_payments.dart';

int _paisa(dynamic v) => v == null ? 0 : ((v as num) * 100).round();

/// Integer paisa -> NUMERIC rupees for the wire. Exact for 2-decimal
/// values: Dart prints the shortest round-trip decimal, which Postgres
/// parses exactly as NUMERIC.
double _rs(int paisa) => paisa / 100;

double _d(dynamic v) => (v as num?)?.toDouble() ?? 0.0;
DateTime? _dt(dynamic v) => v == null ? null : DateTime.parse(v as String);
String? _s(dynamic v) => v as String?;

/// Drop null values so DB defaults (sequences, timestamps) apply on insert.
Map<String, dynamic> _clean(Map<String, dynamic> m) {
  m.removeWhere((_, v) => v == null);
  return m;
}
