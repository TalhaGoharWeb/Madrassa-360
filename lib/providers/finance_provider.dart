/// مالیات فراہم کنندہ — Phase 4 finance rebuild (014_finance.sql)
/// Invoice → payment → receipt → ledger flow. Every query is tenant-scoped
/// via [currentTenantIdProvider]; null (logged out / loading) bails out
/// instead of querying unscoped.
///
/// PERF-C2 (Wave B): load() no longer downloads five full-history
/// tables under one 20s timeout. Each list is a bounded window
/// ([financeListLimit] newest rows + a hasMore flag the UI surfaces),
/// totals come from the `finance_totals` RPC (082) — folding the
/// 200-row ledger slice silently under-reported income/expense past
/// 200 posted rows — each slice times out and fails independently,
/// and mutations refresh only the slices they touched.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../core/observability/app_logger.dart';
import '../core/services/tenant_context.dart';
import '../core/utils/network_timeout.dart';
import '../data/models/finance.dart';
import '../data/repositories/finance_repository.dart';

export '../data/repositories/finance_repository.dart' show FinanceTotals;
import '../core/sync/sync_providers.dart';
import 'auth_provider.dart';

class FinanceState {
  final List<LedgerTransaction> ledger;
  final List<Account> accounts;
  final List<Invoice> invoices;
  final List<Payment> payments;
  final List<ExpenseEntry> expenses;
  final bool isLoading;
  final String? error;

  /// Server totals (082). Null until loaded / when the RPC failed —
  /// [totalIncome]/[totalExpense] then fall back to folding the
  /// bounded ledger window and [totalsUnavailable] tells the UI the
  /// numbers may be partial instead of presenting them as exact.
  final FinanceTotals? totals;
  final bool totalsUnavailable;

  /// True when the server holds more rows than the bounded window
  /// shows — lists must say so, never present truncation as complete.
  final bool ledgerHasMore;
  final bool invoicesHasMore;
  final bool paymentsHasMore;
  final bool expensesHasMore;

  const FinanceState({
    this.ledger = const [],
    this.accounts = const [],
    this.invoices = const [],
    this.payments = const [],
    this.expenses = const [],
    this.isLoading = false,
    this.error,
    this.totals,
    this.totalsUnavailable = false,
    this.ledgerHasMore = false,
    this.invoicesHasMore = false,
    this.paymentsHasMore = false,
    this.expensesHasMore = false,
  });

  FinanceState copyWith({
    List<LedgerTransaction>? ledger,
    List<Account>? accounts,
    List<Invoice>? invoices,
    List<Payment>? payments,
    List<ExpenseEntry>? expenses,
    bool? isLoading,
    String? error,
    bool clearError = false,
    bool clearData = false,
    FinanceTotals? totals,
    bool? totalsUnavailable,
    bool? ledgerHasMore,
    bool? invoicesHasMore,
    bool? paymentsHasMore,
    bool? expensesHasMore,
  }) =>
      FinanceState(
        ledger: clearData ? const [] : (ledger ?? this.ledger),
        accounts: clearData ? const [] : (accounts ?? this.accounts),
        invoices: clearData ? const [] : (invoices ?? this.invoices),
        payments: clearData ? const [] : (payments ?? this.payments),
        expenses: clearData ? const [] : (expenses ?? this.expenses),
        isLoading: isLoading ?? this.isLoading,
        error: clearError ? null : (error ?? this.error),
        totals: clearData ? null : (totals ?? this.totals),
        totalsUnavailable:
            clearData ? false : (totalsUnavailable ?? this.totalsUnavailable),
        ledgerHasMore:
            clearData ? false : (ledgerHasMore ?? this.ledgerHasMore),
        invoicesHasMore:
            clearData ? false : (invoicesHasMore ?? this.invoicesHasMore),
        paymentsHasMore:
            clearData ? false : (paymentsHasMore ?? this.paymentsHasMore),
        expensesHasMore:
            clearData ? false : (expensesHasMore ?? this.expensesHasMore),
      );

  /// Posted ledger only — drafts are not real money yet.
  Iterable<LedgerTransaction> get _posted =>
      ledger.where((e) => e.status == DocStatus.posted);

  /// Integer paisa (REG-P2-022). Server totals when loaded (exact
  /// at any scale); the bounded-window fold only as a fallback,
  /// flagged by [totalsUnavailable].
  int get totalIncome =>
      totals?.postedIncome ??
      _posted.where((e) => e.isIncome).fold(0, (s, e) => s + e.amount);

  int get totalExpense =>
      totals?.postedExpense ??
      _posted.where((e) => !e.isIncome).fold(0, (s, e) => s + e.amount);

  int get balance => totalIncome - totalExpense;

  List<LedgerTransaction> byKind(LedgerKind kind) =>
      ledger.where((e) => e.kind == kind).toList();
}

class FinanceNotifier extends StateNotifier<FinanceState> {
  FinanceNotifier(this._ref, [IFinanceRepository? repo])
      : _repo = repo ??
            LocalFinanceRepository(
                _ref.read(appDatabaseProvider), _ref.read(syncEngineProvider)),
        super(const FinanceState());

  final Ref _ref;
  final IFinanceRepository _repo;

  String? get _tenantId => _ref.read(currentTenantIdProvider);
  String? get _actorId => _ref.read(authProvider).user?.id;

  /// Bounded window per finance list (newest first). One extra
  /// sentinel row is fetched to learn hasMore honestly.
  static const listLimit = 200;

  Future<void> load() => _refresh(_FinanceSlice.values.toSet());

  /// Refresh only [slices], in parallel, each with its own timeout
  /// and failure isolation: one slow table marks its slice stale
  /// (error surfaced) instead of zeroing/killing the whole load
  /// under a single shared timeout (PERF-C2).
  Future<void> _refresh(Set<_FinanceSlice> slices,
      {bool freshTotals = false}) async {
    final tenantId = _tenantId;
    if (tenantId == null) {
      state = state.copyWith(isLoading: false, clearData: true);
      return;
    }
    state = state.copyWith(isLoading: true, clearError: true);

    Future<(List<T>, bool)?> bounded<T>(
        Future<List<T>> Function(int limit) fetch) async {
      final rows = await fetch(listLimit + 1).withNetworkTimeout();
      if (rows.length > listLimit) {
        return (rows.sublist(0, listLimit), true);
      }
      return (rows, false);
    }

    String? firstError;
    Future<void> slice(_FinanceSlice s, Future<void> Function() run) async {
      if (!slices.contains(s)) return;
      try {
        await run();
      } catch (e) {
        AppLogger().warning('FinanceNotifier refresh $s failed', error: e);
        firstError ??= e.toString();
        if (s == _FinanceSlice.totals) {
          state = state.copyWith(totalsUnavailable: true);
        }
      }
    }

    await Future.wait([
      slice(_FinanceSlice.ledger, () async {
        final r = await bounded<LedgerTransaction>(
            (limit) => _repo.getLedger(tenantId: tenantId, limit: limit));
        state = state.copyWith(ledger: r!.$1, ledgerHasMore: r.$2);
      }),
      slice(_FinanceSlice.accounts, () async {
        final rows =
            await _repo.getAccounts(tenantId: tenantId).withNetworkTimeout();
        state = state.copyWith(accounts: rows);
      }),
      slice(_FinanceSlice.invoices, () async {
        final r = await bounded<Invoice>(
            (limit) => _repo.getInvoices(tenantId: tenantId, limit: limit));
        state = state.copyWith(invoices: r!.$1, invoicesHasMore: r.$2);
      }),
      slice(_FinanceSlice.payments, () async {
        final r = await bounded<Payment>(
            (limit) => _repo.getPayments(tenantId: tenantId, limit: limit));
        state = state.copyWith(payments: r!.$1, paymentsHasMore: r.$2);
      }),
      slice(_FinanceSlice.expenses, () async {
        final r = await bounded<ExpenseEntry>(
            (limit) => _repo.getExpenses(tenantId: tenantId, limit: limit));
        state = state.copyWith(expenses: r!.$1, expensesHasMore: r.$2);
      }),
      slice(_FinanceSlice.totals, () async {
        // Shared cached provider: dashboards and this notifier make
        // ONE totals RPC between them. Mutations pass freshTotals so
        // the cache is dropped before re-reading.
        if (freshTotals) {
          _ref.invalidate(financeTotalsProvider);
          _ref.invalidate(recentFinancePaymentsProvider);
        }
        final totals =
            await _ref.read(financeTotalsProvider.future).withNetworkTimeout();
        state = state.copyWith(totals: totals, totalsUnavailable: false);
      }),
    ]);
    state = state.copyWith(isLoading: false, error: firstError);
  }

  /// Records income end-to-end: draft → approved → posted.
  /// Returns an error message, or null on success.
  Future<String?> recordIncome({
    required TransactionCategory sourceType,
    String? donorName,
    required int amountPaisa,
    String? accountId,
    String? description,
  }) async {
    final tenantId = _tenantId;
    if (tenantId == null) return 'No active tenant';
    final actorId = _actorId;
    if (actorId == null) return 'Not signed in';
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      await _repo.recordIncome(
        IncomeEntry(
          tenantId: tenantId,
          sourceType: sourceType,
          donorName: donorName,
          amount: amountPaisa,
          accountId: accountId ?? _defaultAccountId(),
          receivedDate: DateTime.now(),
          description: description,
          createdBy: actorId,
        ),
        tenantId: tenantId,
        actorId: actorId,
      );
      await _refresh({_FinanceSlice.ledger, _FinanceSlice.totals},
          freshTotals: true);
      return null;
    } catch (e) {
      AppLogger().warning('FinanceNotifier.recordIncome failed', error: e);
      state = state.copyWith(isLoading: false, error: e.toString());
      return e.toString();
    }
  }

  /// Records an expense end-to-end: draft → approved → posted.
  Future<String?> recordExpense({
    required String category,
    String? recipient,
    required int amountPaisa,
    String? accountId,
    String? description,
  }) async {
    final tenantId = _tenantId;
    if (tenantId == null) return 'No active tenant';
    final actorId = _actorId;
    if (actorId == null) return 'Not signed in';
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      await _repo.recordExpense(
        ExpenseEntry(
          tenantId: tenantId,
          category: category,
          recipient: recipient,
          amount: amountPaisa,
          accountId: accountId ?? _defaultAccountId(),
          expenseDate: DateTime.now(),
          description: description,
          createdBy: actorId,
        ),
        tenantId: tenantId,
        actorId: actorId,
      );
      await _refresh(
          {_FinanceSlice.expenses, _FinanceSlice.ledger, _FinanceSlice.totals},
          freshTotals: true);
      return null;
    } catch (e) {
      AppLogger().warning('FinanceNotifier.recordExpense failed', error: e);
      state = state.copyWith(isLoading: false, error: e.toString());
      return e.toString();
    }
  }

  /// Records a fee payment: draft → posted. The DB trigger fills the
  /// receipt number and creates the ledger entry + invoice allocation.
  /// [invoiceId] links the payment to an invoice (REG-P2-024): on
  /// posting, `finance_post_payment` (014) allocates it against that
  /// invoice. Null means a general (unallocated) receipt.
  Future<String?> recordPayment({
    String? studentId,
    String? invoiceId,
    String? accountId,
    required int amountPaisa,
    PaymentMethod method = PaymentMethod.cash,
    String? notes,
  }) async {
    final tenantId = _tenantId;
    if (tenantId == null) return 'No active tenant';
    final actorId = _actorId;
    if (actorId == null) return 'Not signed in';
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      await _repo.recordPayment(
        Payment(
          tenantId: tenantId,
          studentId: studentId,
          invoiceId: invoiceId,
          accountId: accountId ?? _defaultAccountId(),
          amount: amountPaisa,
          paymentDate: DateTime.now(),
          method: method,
          notes: notes,
          createdBy: actorId,
        ),
        tenantId: tenantId,
      );
      await _refresh({
        _FinanceSlice.payments,
        _FinanceSlice.invoices,
        _FinanceSlice.ledger,
        _FinanceSlice.totals
      }, freshTotals: true);
      return null;
    } catch (e) {
      AppLogger().warning('FinanceNotifier.recordPayment failed', error: e);
      state = state.copyWith(isLoading: false, error: e.toString());
      return e.toString();
    }
  }

  /// Deletes a DRAFT ledger line. Posted/void rows are immutable
  /// (DB-enforced) — corrections go through reversal entries.
  Future<String?> deleteLedgerDraft(String id) async {
    final tenantId = _tenantId;
    if (tenantId == null) return 'No active tenant';
    try {
      await _repo.deleteLedgerDraft(id, tenantId: tenantId);
      state = state.copyWith(
          ledger: state.ledger.where((e) => e.id != id).toList());
      return null;
    } catch (e) {
      AppLogger().warning('FinanceNotifier.deleteLedgerDraft failed', error: e);
      return e.toString();
    }
  }

  /// Deletes a DRAFT payment. Posted/void rows are immutable
  /// (DB-enforced).
  Future<String?> deletePaymentDraft(String id) async {
    final tenantId = _tenantId;
    if (tenantId == null) return 'No active tenant';
    try {
      await _repo.deletePaymentDraft(id, tenantId: tenantId);
      state = state.copyWith(
          payments: state.payments.where((e) => e.id != id).toList());
      return null;
    } catch (e) {
      AppLogger()
          .warning('FinanceNotifier.deletePaymentDraft failed', error: e);
      return e.toString();
    }
  }

  /// Allocations of one payment across invoices (view-only).
  Future<List<PaymentAllocation>> paymentAllocations(String paymentId) async {
    final tenantId = _tenantId;
    if (tenantId == null) return [];
    try {
      return await _repo.getAllocationsForPayment(paymentId,
          tenantId: tenantId);
    } catch (e) {
      AppLogger()
          .warning('FinanceNotifier.paymentAllocations failed', error: e);
      return [];
    }
  }

  /// Creates an invoice (draft) with its line items, then reloads.
  /// Returns an error message, or null on success.
  Future<String?> createInvoice({
    required String studentId,
    required DateTime issueDate,
    required DateTime dueDate,
    required List<InvoiceItem> items,
    String? billingMonth,
    String? notes,
  }) async {
    final tenantId = _tenantId;
    if (tenantId == null) return 'No active tenant';
    final actorId = _actorId;
    if (actorId == null) return 'Not signed in';
    if (items.isEmpty) return 'کم از کم ایک مد درج کریں';
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      await _repo.createInvoice(
        Invoice(
          tenantId: tenantId,
          studentId: studentId,
          billingMonth: billingMonth,
          issueDate: issueDate,
          dueDate: dueDate,
          notes: notes,
          createdBy: actorId,
        ),
        items,
        tenantId: tenantId,
      );
      await _refresh({_FinanceSlice.invoices}, freshTotals: true);
      return null;
    } catch (e) {
      AppLogger().warning('FinanceNotifier.createInvoice failed', error: e);
      state = state.copyWith(isLoading: false, error: e.toString());
      return e.toString();
    }
  }

  /// Moves an invoice along its lifecycle (draft → issued, issued →
  /// cancelled, …). Returns an error message, or null on success.
  Future<String?> transitionInvoice(String id, InvoiceStatus to) async {
    final tenantId = _tenantId;
    if (tenantId == null) return 'No active tenant';
    try {
      await _repo.transitionInvoice(id, to, tenantId: tenantId);
      await _refresh({_FinanceSlice.invoices}, freshTotals: true);
      return null;
    } catch (e) {
      AppLogger().warning('FinanceNotifier.transitionInvoice failed', error: e);
      return e.toString();
    }
  }

  /// Deletes a DRAFT invoice. Issued/paid rows are immutable
  /// (DB-enforced) — corrections go through cancellation.
  Future<String?> deleteInvoiceDraft(String id) async {
    final tenantId = _tenantId;
    if (tenantId == null) return 'No active tenant';
    try {
      await _repo.deleteInvoiceDraft(id, tenantId: tenantId);
      state = state.copyWith(
          invoices: state.invoices.where((e) => e.id != id).toList());
      return null;
    } catch (e) {
      AppLogger()
          .warning('FinanceNotifier.deleteInvoiceDraft failed', error: e);
      return e.toString();
    }
  }

  /// Creates an expense as a DRAFT for the approval workflow
  /// (draft → approved → posted). Returns an error message, or null.
  Future<String?> createExpenseDraft({
    required String category,
    String? recipient,
    required int amountPaisa,
    String? accountId,
    String? description,
  }) async {
    final tenantId = _tenantId;
    if (tenantId == null) return 'No active tenant';
    final actorId = _actorId;
    if (actorId == null) return 'Not signed in';
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      await _repo.createExpense(
        ExpenseEntry(
          tenantId: tenantId,
          category: category,
          recipient: recipient,
          amount: amountPaisa,
          accountId: accountId ?? _defaultAccountId(),
          expenseDate: DateTime.now(),
          description: description,
          createdBy: actorId,
        ),
        tenantId: tenantId,
      );
      await _refresh({_FinanceSlice.expenses}, freshTotals: true);
      return null;
    } catch (e) {
      AppLogger()
          .warning('FinanceNotifier.createExpenseDraft failed', error: e);
      state = state.copyWith(isLoading: false, error: e.toString());
      return e.toString();
    }
  }

  /// Moves an expense along its lifecycle (draft → approved → posted,
  /// or → voided). Returns an error message, or null on success.
  Future<String?> transitionExpense(String id, DocStatus to) async {
    final tenantId = _tenantId;
    if (tenantId == null) return 'No active tenant';
    try {
      await _repo.transitionExpense(id, to,
          tenantId: tenantId, actorId: _actorId);
      await _refresh(
          {_FinanceSlice.expenses, _FinanceSlice.ledger, _FinanceSlice.totals},
          freshTotals: true);
      return null;
    } catch (e) {
      AppLogger().warning('FinanceNotifier.transitionExpense failed', error: e);
      return e.toString();
    }
  }

  String? _defaultAccountId() =>
      state.accounts.isNotEmpty ? state.accounts.first.id : null;
}

/// Slices of finance state that refresh independently (PERF-C2).
enum _FinanceSlice { ledger, accounts, invoices, payments, expenses, totals }

/// Repository seam so overview providers can call the totals RPC
/// directly instead of triggering a full finance load.
final financeRepositoryProvider = Provider<IFinanceRepository>((ref) {
  return LocalFinanceRepository(
      ref.watch(appDatabaseProvider), ref.watch(syncEngineProvider));
});

final financeProvider =
    StateNotifierProvider<FinanceNotifier, FinanceState>((ref) {
  final notifier = FinanceNotifier(ref, ref.watch(financeRepositoryProvider));
  // PERF-C2: nothing triggered the initial load (tabs only retried
  // on error), so finance lists sat empty until a mutation. Load
  // lazily on first watch and whenever the tenant changes — the
  // bounded slices make this cheap; dashboards use
  // [financeTotalsProvider] and never trigger this.
  ref.listen<String?>(currentTenantIdProvider, (prev, next) {
    if (prev != next) notifier.load();
  });
  Future.microtask(notifier.load);
  return notifier;
});

/// Server finance totals (082) as a standalone cached provider —
/// dashboards/hub read this instead of triggering a finance load.
/// Invalidated by [FinanceNotifier] whenever its totals slice
/// refreshes (i.e. after money mutations).
final financeTotalsProvider = FutureProvider<FinanceTotals?>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return null;
  return ref
      .watch(financeRepositoryProvider)
      .getFinanceTotals(tenantId: tenantId);
});

/// Newest five finance payments for activity feeds — bounded,
/// never the payment history.
final recentFinancePaymentsProvider =
    FutureProvider<List<Payment>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];
  return ref
      .watch(financeRepositoryProvider)
      .getPayments(tenantId: tenantId, limit: 5);
});
