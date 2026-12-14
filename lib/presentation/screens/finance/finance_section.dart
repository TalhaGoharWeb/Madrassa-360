/// Finance hub sections (Wave H: extracted from finance_hub_screen
/// to break the hub <-> dashboard-tab import cycle — the dashboard
/// tab needs only this enum, not the hub screen).
library;

import 'package:flutter/material.dart';

/// The finance areas of the hub.
enum FinanceSection {
  /// مالی ڈیش بورڈ
  dashboard,

  /// واجبات
  dues,

  /// انوائسز
  invoices,

  /// ادائیگیاں
  payments,

  /// لیجر
  ledger,

  /// اخراجات
  expenses,

  /// عطیات
  donations,

  /// تنخواہ
  salary,

  /// مالی رپورٹس
  reports,
}

/// Shell destination id for a section.
extension FinanceSectionNav on FinanceSection {
  String get destinationId {
    switch (this) {
      case FinanceSection.dashboard:
        return 'finance_dashboard';
      case FinanceSection.dues:
        return 'finance_dues';
      case FinanceSection.invoices:
        return 'finance_invoices';
      case FinanceSection.payments:
        return 'finance_payments';
      case FinanceSection.ledger:
        return 'finance_ledger';
      case FinanceSection.expenses:
        return 'finance_expenses';
      case FinanceSection.donations:
        return 'finance_donations';
      case FinanceSection.salary:
        return 'finance_salary';
      case FinanceSection.reports:
        return 'finance_reports';
    }
  }

  String get labelUr {
    switch (this) {
      case FinanceSection.dashboard:
        return 'مالی ڈیش بورڈ';
      case FinanceSection.dues:
        return 'واجبات';
      case FinanceSection.invoices:
        return 'انوائسز';
      case FinanceSection.payments:
        return 'ادائیگیاں';
      case FinanceSection.ledger:
        return 'لیجر';
      case FinanceSection.expenses:
        return 'اخراجات';
      case FinanceSection.donations:
        return 'عطیات';
      case FinanceSection.salary:
        return 'تنخواہ';
      case FinanceSection.reports:
        return 'مالی رپورٹس';
    }
  }

  IconData get icon {
    switch (this) {
      case FinanceSection.dashboard:
        return Icons.dashboard_outlined;
      case FinanceSection.dues:
        return Icons.pending_actions_outlined;
      case FinanceSection.invoices:
        return Icons.receipt_long_outlined;
      case FinanceSection.payments:
        return Icons.account_balance_wallet_outlined;
      case FinanceSection.ledger:
        return Icons.book_outlined;
      case FinanceSection.expenses:
        return Icons.shopping_cart_outlined;
      case FinanceSection.donations:
        return Icons.volunteer_activism_outlined;
      case FinanceSection.salary:
        return Icons.payments_outlined;
      case FinanceSection.reports:
        return Icons.bar_chart_outlined;
    }
  }
}
