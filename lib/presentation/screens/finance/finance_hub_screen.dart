/// مالی — متحد مالیاتی مرکز (Phase 9)
/// Unified finance hub.
///
/// One shell destination per finance area (مالی ڈیش بورڈ، واجبات،
/// انوائسز، ادائیگیاں، لیجر، اخراجات) all rendered by [FinanceHubScreen]
/// with the requested [FinanceSection]. The section chip bar at the top
/// switches through the real shell destinations via [requestShellNav],
/// so the rail/drawer selection stays in sync and every section keeps
/// its own permission gate from [navDestinations].
///
/// Data comes from the two existing repositories — [fee_repository] via
/// [fee_provider] and [finance_repository] via [finance_provider] — which
/// stay separate (no merges, no schema changes). [FinanceHubOverview]
/// and the view adapters in [financial_views] are the only bridge, and
/// they are read-only.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/design/m360.dart';
import '../../../providers/finance_provider.dart';
import '../../shell/shell_nav.dart';
import '../../shell/shell_page_body.dart';
import '../reports/reports_hub_screen.dart';
import 'donations_tab.dart';
import 'finance_dashboard_tab.dart';
import 'finance_dues_tab.dart';
import 'finance_expenses_tab.dart';
import 'finance_invoices_tab.dart';
import 'finance_ledger_tab.dart';
import 'finance_payments_tab.dart';
import 'salary_tab.dart';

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

/// Unified finance hub — renders [section]; the chip bar switches
/// between the seven real shell destinations.
class FinanceHubScreen extends ConsumerWidget {
  const FinanceHubScreen({super.key, required this.section});

  final FinanceSection section;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // UI-H1: the PageHeader scrolls away with the section content;
    // only the section-chip bar (the navigation between finance
    // areas) stays pinned. Header + chips pinned inside the shell
    // chrome ate ~half of a 360x780 phone before any finance row.
    return ShellPageBody(
      child: M360ScrollingHeaderPage(
        // Horizontal gutter matching the tab content below: without
        // it the header text sat flush to the screen edge and the
        // «مالی» eyebrow clipped (phase 11, user screenshot). The
        // tab bodies pad themselves, so the page gutter is 0 and
        // the header carries the gutter.
        gutter: 0,
        header: Padding(
          padding: const EdgeInsets.symmetric(horizontal: M360Spacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PageHeader(
                title: section.labelUr,
                breadcrumb: 'مالی',
                description: _description,
              ),
              // PERF-C2 honesty banner (bounded window / partial
              // totals). Lives in the scrolling header: the body is
              // an unbounded-height scrollable, so a Column+Expanded
              // wrapper there overflows.
              _FinanceWindowBanner(section: section),
            ],
          ),
        ),
        sticky: _SectionChips(active: section),
        stickyHeight: 56,
        body: _sectionBody(),
      ),
    );
  }

  String get _description {
    switch (section) {
      case FinanceSection.dashboard:
        return 'آمدن، اخراجات، واجبات اور بقایاجات کا خلاصہ';
      case FinanceSection.dues:
        return 'طلبہ کے بقایاجات اور واجب الادا فیس';
      case FinanceSection.invoices:
        return 'انوائسز — مسودہ، جاری اور منسوخی';
      case FinanceSection.payments:
        return 'وصول شدہ ادائیگیوں کا ریکارڈ';
      case FinanceSection.ledger:
        return 'مالیاتی لیجر — آمدن و اخراجات کی حتمی کتاب';
      case FinanceSection.expenses:
        return 'اخراجات کا اندراج اور منظوری';
      case FinanceSection.donations:
        return 'چندہ، زکوٰۃ، صدقہ اور فطرہ — مد وار حساب اور رسید';
      case FinanceSection.salary:
        return 'عملے کی ماہانہ تنخواہ، کٹوتی اور پرچی';
      case FinanceSection.reports:
        return 'فیس، واجبات اور مالیاتی رپورٹس کا مکمل کیٹلاگ';
    }
  }

  Widget _sectionBody() {
    switch (section) {
      case FinanceSection.dashboard:
        return const FinanceDashboardTab();
      case FinanceSection.dues:
        return const FinanceDuesTab();
      case FinanceSection.invoices:
        return const FinanceInvoicesTab();
      case FinanceSection.payments:
        return const FinancePaymentsTab();
      case FinanceSection.ledger:
        return const FinanceLedgerTab();
      case FinanceSection.expenses:
        return const FinanceExpensesTab();
      case FinanceSection.donations:
        return const FinanceDonationsTab();
      case FinanceSection.salary:
        return const FinanceSalaryTab();
      case FinanceSection.reports:
        return const ReportsHubScreen();
    }
  }
}

/// PERF-C2 honesty banner: finance lists are bounded windows (newest
/// 200) and totals come from the server aggregate. When older rows
/// exist beyond the window — or the aggregate was unavailable and
/// totals fold only the window — say so plainly instead of presenting
/// a truncated list/partial total as complete.
class _FinanceWindowBanner extends ConsumerWidget {
  const _FinanceWindowBanner({required this.section});

  final FinanceSection section;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Only sections whose tabs already watch financeProvider get the
    // banner — watching it from the dashboard section would create
    // the notifier (and its database dependency) where the overview
    // provider alone sufficed.
    final relevant = section == FinanceSection.ledger ||
        section == FinanceSection.invoices ||
        section == FinanceSection.payments ||
        section == FinanceSection.expenses;
    if (!relevant) return const SizedBox.shrink();
    final state = ref.watch(financeProvider);
    final hasMore = switch (section) {
      FinanceSection.ledger => state.ledgerHasMore,
      FinanceSection.invoices => state.invoicesHasMore,
      FinanceSection.payments => state.paymentsHasMore,
      FinanceSection.expenses => state.expensesHasMore,
      _ => false,
    };
    final partialTotals =
        state.totalsUnavailable && section == FinanceSection.ledger;
    if (!hasMore && !partialTotals) return const SizedBox.shrink();
    final message = partialTotals
        ? 'مجموعی حساب اس وقت دستیاب نہیں — دکھائے گئے اعداد تازہ ترین ریکارڈ پر مبنی ہیں اور نامکمل ہو سکتے ہیں۔'
        : 'مزید پرانے ریکارڈ موجود ہیں — یہاں تازہ ترین 200 دکھائے جا رہے ہیں۔ مجموعی حساب مکمل ریکارڈ پر مبنی ہے۔';
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: M360Spacing.xs),
      padding: const EdgeInsets.symmetric(
          horizontal: M360Spacing.sm, vertical: M360Spacing.xs),
      decoration: BoxDecoration(
        color: context.fg(AppColors.warning).withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(Icons.info_outline,
              size: 18, color: context.fg(AppColors.warning)),
          const SizedBox(width: 8),
          Expanded(child: Text(message)),
        ],
      ),
    );
  }
}

/// Horizontal section switcher — navigates the real shell destinations
/// so nav selection stays in sync.
class _SectionChips extends ConsumerWidget {
  const _SectionChips({required this.active});

  final FinanceSection active;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(
          horizontal: M360Spacing.md, vertical: M360Spacing.xxs),
      child: Row(
        children: [
          for (final s in FinanceSection.values) ...[
            ChoiceChip(
              label: Text(s.labelUr),
              // Avatar icon follows selection (phase 11): the theme
              // default left it muted teal-grey on the selected chip,
              // dimmer than its label.
              avatar: Icon(
                s.icon,
                size: 18,
                color: s == active
                    ? context.fg(AppColors.primary)
                    : Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              selected: s == active,
              onSelected: (_) {
                if (s != active) requestShellNav(ref, s.destinationId);
              },
              selectedColor:
                  context.fg(AppColors.primary.withValues(alpha: 0.15)),
              checkmarkColor: context.fg(AppColors.primary),
            ),
            const SizedBox(width: 8),
          ],
        ],
      ),
    );
  }
}
