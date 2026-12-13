/// مالیاتی جائزہ فراہم کنندہ
/// Finance overview provider — wires [FinanceHubOverview] to the
/// server aggregates (migration 082, PERF-C1/C2).
///
/// * Fee numbers → [feeAggregateProvider] (`dashboard_fee_totals`).
/// * Posted ledger totals + month collection → [financeTotalsProvider]
///   (`finance_totals`).
/// * Top dues → [outstandingFeesProvider] (unpaid rows only).
/// * Recent payments → [recentFinancePaymentsProvider] (newest 5).
///
/// Previously this folded the ENTIRE fee history plus a five-table
/// finance load on the phone. Read-only: every write path stays on
/// the real existing notifiers ([FeeNotifier], [FinanceNotifier]).

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/fee_provider.dart';
import '../../../providers/finance_provider.dart';
import 'financial_views.dart';

/// Aggregated finance-dashboard numbers from the server aggregates.
/// Keeps the `Provider<AsyncValue<…>>` shape consumers already use:
/// loading until the fee aggregate arrives, error if it fails.
final financeHubOverviewProvider =
    Provider<AsyncValue<FinanceHubOverview>>((ref) {
  final totals = ref.watch(financeTotalsProvider).valueOrNull;
  final outstanding = ref.watch(outstandingFeesProvider).valueOrNull;
  final recent = ref.watch(recentFinancePaymentsProvider).valueOrNull;
  return ref.watch(feeAggregateProvider).whenData(
        (agg) => FinanceHubOverview(
          // Rupees -> paisa at this boundary (exact for 2-decimals).
          totalOutstanding: ((agg?.outstanding ?? 0) * 100).round(),
          monthCollected: totals?.monthCollected ?? 0,
          pendingRecords: agg?.outstandingRecords ?? 0,
          overdueRecords: agg?.overdueRecords ?? 0,
          postedIncome: totals?.postedIncome ?? 0,
          postedExpense: totals?.postedExpense ?? 0,
          topDues: outstanding == null
              ? const []
              : OutstandingBalanceView.aggregate(outstanding).take(5).toList(),
          recentPayments: recent ?? const [],
        ),
      );
});

/// Outstanding balances per student, derived from unpaid fee rows
/// only ([outstandingFeesProvider]) — never the full fee history.
final outstandingBalancesProvider =
    Provider<AsyncValue<List<OutstandingBalanceView>>>((ref) {
  return ref
      .watch(outstandingFeesProvider)
      .whenData((fees) => OutstandingBalanceView.aggregate(fees));
});
