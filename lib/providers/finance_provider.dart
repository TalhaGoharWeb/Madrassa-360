/// مالیات فراہم کنندہ — Phase 4 finance rebuild (014_finance.sql)
/// Invoice → payment → receipt → ledger flow. Every query is tenant-scoped
/// via [currentTenantIdProvider]; null (logged out / loading) bails out
/// instead of querying unscoped.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../core/observability/app_logger.dart';
import '../core/services/tenant_context.dart';
import '../core/utils/network_timeout.dart';
import '../data/models/finance.dart';
import '../data/repositories/finance_repository.dart';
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

  const FinanceState({
    this.ledger = const [],
    this.accounts = const [],
    this.invoices = const [],
    this.payments = const [],
    this.expenses = const [],
    this.isLoading = false,
    this.error,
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
  }) =>
      FinanceState(
        ledger: clearData ? const [] : (ledger ?? this.ledger),
        accounts: clearData ? const [] : (accounts ?? this.accounts),
        invoices: clearData ? const [] : (invoices ?? this.invoices),
        payments: clearData ? const [] : (payments ?? this.payments),
        expenses: clearData ? const [] : (expenses ?? this.expenses),
        isLoading: isLoading ?? this.isLoading,
        error: clearError ? null : (error ?? this.error),
      );

  /// Posted ledger only — drafts are not real money yet.
  Iterable<LedgerTransaction> get _posted =>
      ledger.where((e) => e.status == DocStatus.posted);

  /// Integer paisa (REG-P2-022): ledger amounts are int paisa end to end.
  int get totalIncome =>
      _posted.where((e) => e.isIncome).fold(0, (s, e) => s + e.amount);

  int get totalExpense =>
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

  Future<void> load() async {
    final tenantId = _tenantId;
    if (tenantId == null) {
      state = state.copyWith(isLoading: false, clearData: true);
      return;
    }
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      final results = await Future.wait([
        _repo.getLedger(tenantId: tenantId),
        _repo.getAccounts(tenantId: tenantId),
        _repo.getInvoices(tenantId: tenantId),
        _repo.getPayments(tenantId: tenantId),
        _repo.getExpenses(tenantId: tenantId),
      ]).withNetworkTimeout();
      state = state.copyWith(
        isLoading: false,
        ledger: results[0] as List<LedgerTransaction>,
        accounts: results[1] as List<Account>,
        invoices: results[2] as List<Invoice>,
        payments: results[3] as List<Payment>,
        expenses: results[4] as List<ExpenseEntry>,
      );
    } catch (e) {
      AppLogger().warning('FinanceNotifier.load failed', error: e);
      state = state.copyWith(isLoading: false, error: e.toString());
    }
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
      await load();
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
      await load();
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
      await load();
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
      await load();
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
      await load();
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
      await load();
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
      await load();
      return null;
    } catch (e) {
      AppLogger().warning('FinanceNotifier.transitionExpense failed', error: e);
      return e.toString();
    }
  }

  String? _defaultAccountId() =>
      state.accounts.isNotEmpty ? state.accounts.first.id : null;
}

final financeProvider = StateNotifierProvider<FinanceNotifier, FinanceState>(
    (ref) => FinanceNotifier(ref));
