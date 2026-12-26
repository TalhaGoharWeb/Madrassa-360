/// فنانس ریپوزیٹری — LOCAL-FIRST (Phase 5 offline-first sync).
///
/// Tenant-scoped access for the invoice → payment → receipt → ledger
/// flow. Every query is scoped with an explicit [tenantId] (the provider
/// reads it from `currentTenantIdProvider` and bails when null — RLS is
/// the server-side backstop).
///
/// State-machine notes (enforced DB-side by RLS + triggers):
///  * inserts are always `draft`; posting is a separate status update
///    (draft → posted for payments/ledger; draft → approved → posted for
///    income/expenses/refunds);
///  * posted/void rows are immutable — no client update/delete path exists
///    for them; corrections are reversal entries (refunds / void invoices /
///    reversing ledger rows);
///  * audit rows are written by DB triggers (public.finance_audit()).
///
/// Offline-first contract (Phase 5):
///  * **READS remain remote** (Supabase selects below) — the local finance
///    tables (`accounts`, `transactions`, `income`, `expenses`, `invoices`,
///    `invoice_items`, `payments`, `refunds`, `discounts`, `scholarships`)
///    are write-cache + queue support until pull is enabled.
///  * **WRITES go to Drift + a `sync_queue` row in the SAME transaction**
///    via [SyncEngine.writeLocalRow] / [SyncEngine.softDeleteLocalRow] +
///    [SyncQueue.enqueue], then opportunistically trigger
///    [SyncEngine.syncNow]. Direct Supabase writes are FORBIDDEN — the
///    sync engine is the only writer to the server (via the `sync_apply`
///    RPC).
///  * Multi-step flows mirror the server sequence as separate local+queue
///    ops (FIFO per entity preserves order; server triggers fire
///    identically when the ops land).
///  * DOCUMENTED EXCEPTION (REG-P2-043, migration 056): [createInvoice]
///    cannot be expressed as separate queue ops without risking an orphan
///    draft header, so its ONLINE path calls the `finance_create_invoice`
///    RPC directly (header + items in one server transaction, idempotent
///    on the client-generated invoice id) — the same exception the fee
///    flow already takes for `fee_apply_payment` (048). Offline it falls
///    back to one local transaction (header + items + queue rows), so a
///    crash mid-loop still rolls everything back.
///  * Posted financial rows converge via sync; server-computed fields
///    (receipt_number, invoice totals, ledger auto-entries, allocations)
///    only appear AFTER the row syncs — the local model returned by a
///    write reflects what was stored locally, not the server's computed
///    values.
///  * New rows use client-generated UUIDs ([Uuid.v4]) — the server ids
///    are UUID type and the RPC requires valid UUID or empty.
///
/// Public method signatures are IDENTICAL to the previous Supabase
/// implementation.

import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../../data/local/app_database.dart' hide SyncQueue;
import '../../core/notifications/notification_triggers.dart';
import '../../core/observability/app_logger.dart';
import '../../core/sync/sync_engine.dart';
import '../../core/utils/network_timeout.dart';
import '../../core/utils/paged_query.dart';
import '../models/finance.dart';
import '../../core/services/supabase_service.dart';
import 'network_error.dart';

// ─────────────────────────────────────────────
// Interface (unchanged)
// ─────────────────────────────────────────────

/// Server-computed finance totals (`finance_totals` RPC, 082 —
/// PERF-C2). Integer paisa end to end; the RPC returns NUMERIC
/// rupees and conversion happens here, once. Posted ledger only;
/// month collection from POSTED payments only; cash balance is
/// opening ± posted ledger on active نقد/cash accounts.
class FinanceTotals {
  const FinanceTotals({
    required this.postedIncome,
    required this.postedExpense,
    required this.todayIncome,
    required this.todayExpense,
    required this.monthCollected,
    required this.cashBalance,
  });

  final int postedIncome;
  final int postedExpense;
  final int todayIncome;
  final int todayExpense;
  final int monthCollected;
  final int cashBalance;

  int get balance => postedIncome - postedExpense;

  factory FinanceTotals.fromJson(Map<String, dynamic> j) {
    int paisa(String k) => (((j[k] as num?) ?? 0) * 100).round();
    return FinanceTotals(
      postedIncome: paisa('posted_income'),
      postedExpense: paisa('posted_expense'),
      todayIncome: paisa('today_income'),
      todayExpense: paisa('today_expense'),
      monthCollected: paisa('month_collected'),
      cashBalance: paisa('cash_balance'),
    );
  }
}

abstract class IFinanceRepository {
  /// One bounded RPC response with every finance total (082).
  Future<FinanceTotals> getFinanceTotals({required String tenantId});

  // accounts
  Future<List<Account>> getAccounts({required String tenantId, int? limit});
  Future<Account> createAccount(Account a, {required String tenantId});
  Future<Account> updateAccount(Account a, {required String tenantId});
  Future<void> deleteAccount(String id, {required String tenantId});

  // ledger
  Future<List<LedgerTransaction>> getLedger(
      {required String tenantId, int limit = 200});
  Future<LedgerTransaction> createLedgerDraft(LedgerTransaction e,
      {required String tenantId});
  Future<LedgerTransaction> postLedgerEntry(String id,
      {required String tenantId});
  Future<void> deleteLedgerDraft(String id, {required String tenantId});

  // income / expenses (draft → approved → posted)
  Future<List<IncomeEntry>> getIncome({required String tenantId, int? limit});
  Future<IncomeEntry> createIncome(IncomeEntry e, {required String tenantId});
  Future<IncomeEntry> transitionIncome(String id, DocStatus to,
      {required String tenantId, String? actorId});

  Future<List<ExpenseEntry>> getExpenses(
      {required String tenantId, int? limit});
  Future<ExpenseEntry> createExpense(ExpenseEntry e,
      {required String tenantId});
  Future<ExpenseEntry> transitionExpense(String id, DocStatus to,
      {required String tenantId, String? actorId});

  /// Full flow: draft → approved → posted (single call for the UI).
  Future<IncomeEntry> recordIncome(IncomeEntry e,
      {required String tenantId, required String actorId});
  Future<ExpenseEntry> recordExpense(ExpenseEntry e,
      {required String tenantId, required String actorId});

  // invoices
  Future<List<Invoice>> getInvoices(
      {required String tenantId,
      String? studentId,
      InvoiceStatus? status,
      int? limit});
  Future<Invoice> getInvoice(String id, {required String tenantId});
  Future<Invoice> createInvoice(Invoice inv, List<InvoiceItem> items,
      {required String tenantId});
  Future<Invoice> transitionInvoice(String id, InvoiceStatus to,
      {required String tenantId});
  Future<void> deleteInvoiceDraft(String id, {required String tenantId});

  // payments (draft → posted; posting auto-creates ledger + allocation)
  Future<List<Payment>> getPayments(
      {required String tenantId, String? studentId, int? limit});
  Future<Payment> getPayment(String id, {required String tenantId});

  /// Full flow: insert draft → post. Returns the LOCAL posted payment —
  /// `receipt_number` is filled by the DB trigger and only appears after
  /// the row syncs (see the doc comment at the top of this file).
  ///
  /// [idempotencyKey]: pass a stable UUID per logical payment attempt.
  /// A retry (e.g. after a timeout) with the same key returns the already-
  /// queued payment instead of minting a second charge. The key is stored
  /// on the row and enforced server-side by `ux_payments_idem` (042).
  Future<Payment> recordPayment(Payment p,
      {required String tenantId, String? idempotencyKey});
  Future<void> deletePaymentDraft(String id, {required String tenantId});
  Future<List<PaymentAllocation>> getAllocationsForPayment(String paymentId,
      {required String tenantId});

  // NOTE (Wave 4, REG-P2-027): the refunds, discounts and scholarships
  // surface was removed — the repository methods existed but had zero UI
  // callers, so no discount, refund or scholarship could ever be issued
  // through the app. The models and local tables stay (they are part of
  // the finance schema), but the dead repo surface is gone rather than
  // left advertising a capability the app cannot perform. If a finance
  // UI for these is built later, re-add the methods here first.
  // fee structures
  Future<List<FeeStructure>> getFeeStructures({required String tenantId});
  Future<List<FeeItem>> getFeeItems(String structureId,
      {required String tenantId});
}

// ─────────────────────────────────────────────
// Local-first implementation
// ─────────────────────────────────────────────

class LocalFinanceRepository implements IFinanceRepository {
  /// [client] is a test seam: production passes nothing and the global
  /// [SupabaseService.client] is used. Unit tests inject a fake client
  /// to prove the atomic-createInvoice contract without a live database
  /// (same pattern as [LocalFeeRepository]).
  LocalFinanceRepository(this._db, this._engine, {SupabaseClient? client})
      : _clientOverride = client;

  final AppDatabase _db;

  /// Null when logged out / no active tenant — writes still enqueue
  /// locally and sync later; the opportunistic trigger is skipped.
  final SyncEngine? _engine;

  final SupabaseClient? _clientOverride;

  /// Reads stay on the server until pull is enabled (see file doc).
  SupabaseClient get _client => _clientOverride ?? SupabaseService.client;

  String get _nowIso => DateTime.now().toUtc().toIso8601String();

  String _newId() => const Uuid().v4();

  /// Indexed envelope columns per finance table (matches the sibling's
  /// Drift schema; everything not listed keeps an empty map).
  ///
  /// NOTE: the local `invoices` table requires `student_id` NOT NULL with
  /// no default — the envelope insert MUST carry it (the old
  /// `createInvoice` passed `{}` here, so its local header write always
  /// failed with `NOT NULL constraint failed: invoices.student_id`).
  /// `status` is carried too (the table defaults it to 'unpaid', which
  /// would mislabel a draft); `total` keeps its 0.0 default until the
  /// server recomputes it on sync.
  Map<String, Object?> _indexedFor(String table, Map<String, dynamic> row) {
    switch (table) {
      case 'accounts':
        return {'code': row['code']};
      case 'invoices':
        return {
          'student_id': row['student_id'],
          'status': row['status'],
        };
      case 'discounts':
      case 'invoice_items':
        return {'invoice_id': row['invoice_id']};
      case 'scholarships':
        return {'student_id': row['student_id']};
      default:
        return const {};
    }
  }

  void _notify() {
    _engine?.notifyLocalChange();
    unawaited(_engine?.syncNow() ?? Future.value());
  }

  /// REG-P2-041 / PERF-H3: list reads page with `.range()` via
  /// [fetchAllPages] — PostgREST's 1,000-row cap never truncates
  /// silently. [maxRows] is an explicit caller cap (the finance
  /// provider passes a bounded window + sentinel for hasMore).
  Future<List<T>> _fetchAll<T>(
    Future<List<dynamic>> Function(int from, int to) fetchPage,
    T Function(Map<String, dynamic>) fromJson, {
    int? maxRows,
  }) =>
      fetchAllPages(fetchPage, fromJson, maxRows: maxRows);

  @override
  Future<FinanceTotals> getFinanceTotals({required String tenantId}) async {
    final now = DateTime.now();
    String ymd(DateTime d) =>
        '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    final res = await _client.rpc('finance_totals', params: {
      'p_tenant_id': tenantId,
      'p_month_start': ymd(DateTime(now.year, now.month, 1)),
      'p_next_month_start': ymd(DateTime(now.year, now.month + 1, 1)),
      'p_today': ymd(now),
    }).withNetworkTimeout();
    return FinanceTotals.fromJson(Map<String, dynamic>.from(res as Map));
  }

  /// Finds a locally-queued payment by idempotency key (retry dedupe).
  /// Scans unsynced queue payloads — the source of truth for payments that
  /// have not reached the server yet.
  Future<Payment?> _findQueuedPaymentByKey(String key, String tenantId) async {
    try {
      final q = await _db.customSelect(
        "SELECT payload_json FROM sync_queue WHERE tenant_id = ? AND entity = 'payments' AND sync_status != 'done'",
        variables: [Variable.withString(tenantId)],
      ).get();
      for (final row in q) {
        final payload = row.data['payload_json'];
        if (payload is String) {
          try {
            final m = Map<String, dynamic>.from(jsonDecode(payload) as Map);
            if (m['idempotency_key'] == key) {
              return Payment.fromJson(m);
            }
          } catch (e) {
            AppLogger().warning(
                'LocalFinanceRepository._findQueuedPaymentByKey: JSON decode failed, using fallback',
                error: e);
          }
        }
      }
    } catch (e) {
      AppLogger().warning(
          'LocalFinanceRepository._findQueuedPaymentByKey failed',
          error: e);
      // Best-effort dedupe: on any error, fall through and create.
      // The server-side ux_payments_idem index is the hard backstop.
    }
    return null;
  }

  /// Generic create/update: envelope upsert + queue row in ONE transaction,
  /// returns the LOCAL model (server converges on sync).
  Future<T> _save<T>({
    required String table,
    required String id,
    required String tenantId,
    required Map<String, dynamic> data,
    required T Function(Map<String, dynamic>) fromData,
  }) async {
    final exists = await SyncQueue.rowExists(_db, table, tenantId, id);
    final baseRev = await SyncQueue.currentRevision(_db, table, tenantId, id);
    final nowIso = _nowIso;
    final row = <String, dynamic>{
      ...data,
      'id': id,
      'tenant_id': tenantId,
    };
    await _db.transaction(() async {
      await SyncEngine.writeLocalRow(
        _db,
        table: table,
        id: id,
        tenantId: tenantId,
        indexed: _indexedFor(table, row),
        data: row,
      );
      await SyncQueue.enqueue(
        _db,
        tenantId: tenantId,
        entity: table,
        entityId: id,
        operation: exists ? 'update' : 'create',
        payload: {...row, 'updated_at': nowIso},
        baseRevision: baseRev,
      );
    });
    _notify();
    return fromData(row);
  }

  /// Status transition on a document table: merge {'status': to, ...?extra}
  /// into the existing local row's data and enqueue the update. When no
  /// local row exists, the update still enqueues with a minimal payload
  /// (baseRevision 0) so the server converges.
  Future<Map<String, dynamic>> _transition({
    required String table,
    required String id,
    required String tenantId,
    required String to,
    Map<String, dynamic>? extra,
  }) async {
    final nowIso = _nowIso;
    final existing = await LocalRows.byId(_db, table, tenantId, id);
    final previous = (existing?['_data'] as Map<String, dynamic>?) ?? const {};
    final row = <String, dynamic>{
      ...previous,
      ...?extra,
      'id': id,
      'tenant_id': tenantId,
      'status': to,
    };
    final baseRev = existing == null
        ? 0
        : (existing['server_revision'] as num?)?.toInt() ?? 0;
    await _db.transaction(() async {
      await SyncEngine.writeLocalRow(
        _db,
        table: table,
        id: id,
        tenantId: tenantId,
        indexed: _indexedFor(table, row),
        data: row,
      );
      await SyncQueue.enqueue(
        _db,
        tenantId: tenantId,
        entity: table,
        entityId: id,
        operation: 'update',
        payload: {...row, 'updated_at': nowIso},
        baseRevision: baseRev,
      );
    });
    _notify();
    return row;
  }

  /// Soft-delete a draft document locally + enqueue the delete.
  Future<void> _deleteDraft({
    required String table,
    required String id,
    required String tenantId,
  }) async {
    final nowIso = _nowIso;
    final baseRev = await SyncQueue.currentRevision(_db, table, tenantId, id);
    await _db.transaction(() async {
      await SyncEngine.softDeleteLocalRow(
        _db,
        table: table,
        id: id,
        tenantId: tenantId,
      );
      await SyncQueue.enqueue(
        _db,
        tenantId: tenantId,
        entity: table,
        entityId: id,
        operation: 'delete',
        payload: {'id': id, 'tenant_id': tenantId, 'updated_at': nowIso},
        baseRevision: baseRev,
      );
    });
    _notify();
  }

  // ── accounts (reads: remote) ──

  @override
  Future<List<Account>> getAccounts(
      {required String tenantId, int? limit}) async {
    return _fetchAll<Account>(
      (from, to) => _client
          .from('accounts')
          .select()
          .eq('tenant_id', tenantId)
          .isFilter('deleted_at', null)
          .order('code')
          .range(from, to),
      Account.fromJson,
      maxRows: limit,
    );
  }

  @override
  Future<Account> createAccount(Account a, {required String tenantId}) async {
    return _save<Account>(
      table: 'accounts',
      id: _newId(),
      tenantId: tenantId,
      data: a.toJson(),
      fromData: Account.fromJson,
    );
  }

  @override
  Future<Account> updateAccount(Account a, {required String tenantId}) async {
    return _save<Account>(
      table: 'accounts',
      id: a.id!,
      tenantId: tenantId,
      data: a.toJson(),
      fromData: Account.fromJson,
    );
  }

  @override
  Future<void> deleteAccount(String id, {required String tenantId}) =>
      _deleteDraft(table: 'accounts', id: id, tenantId: tenantId);

  // ── ledger (reads: remote) ──

  @override
  Future<List<LedgerTransaction>> getLedger(
      {required String tenantId, int limit = 200}) async {
    return _fetchAll<LedgerTransaction>(
      (from, to) => _client
          .from('transactions')
          .select()
          .eq('tenant_id', tenantId)
          .isFilter('deleted_at', null)
          .order('entry_date', ascending: false)
          .order('created_at', ascending: false)
          .range(from, to),
      LedgerTransaction.fromJson,
      maxRows: limit,
    );
  }

  @override
  Future<LedgerTransaction> createLedgerDraft(LedgerTransaction e,
      {required String tenantId}) async {
    return _save<LedgerTransaction>(
      table: 'transactions',
      id: _newId(),
      tenantId: tenantId,
      data: {...e.toJson(), 'status': DocStatus.draft.dbValue},
      fromData: LedgerTransaction.fromJson,
    );
  }

  @override
  Future<LedgerTransaction> postLedgerEntry(String id,
      {required String tenantId}) async {
    final row = await _transition(
      table: 'transactions',
      id: id,
      tenantId: tenantId,
      to: DocStatus.posted.dbValue,
    );
    return LedgerTransaction.fromJson(row);
  }

  @override
  Future<void> deleteLedgerDraft(String id, {required String tenantId}) async {
    await _deleteDraft(table: 'transactions', id: id, tenantId: tenantId);
  }

  // ── income (reads: remote) ──

  @override
  Future<List<IncomeEntry>> getIncome(
      {required String tenantId, int? limit}) async {
    return _fetchAll<IncomeEntry>(
      (from, to) => _client
          .from('income')
          .select()
          .eq('tenant_id', tenantId)
          .isFilter('deleted_at', null)
          .order('received_date', ascending: false)
          .range(from, to),
      IncomeEntry.fromJson,
      maxRows: limit,
    );
  }

  @override
  Future<IncomeEntry> createIncome(IncomeEntry e,
      {required String tenantId}) async {
    return _save<IncomeEntry>(
      table: 'income',
      id: _newId(),
      tenantId: tenantId,
      data: {...e.toJson(), 'status': DocStatus.draft.dbValue},
      fromData: IncomeEntry.fromJson,
    );
  }

  @override
  Future<IncomeEntry> transitionIncome(String id, DocStatus to,
      {required String tenantId, String? actorId}) async {
    final extra = to == DocStatus.approved && actorId != null
        ? {'approved_by': actorId}
        : null;
    final row = await _transition(
      table: 'income',
      id: id,
      tenantId: tenantId,
      to: to.dbValue,
      extra: extra,
    );
    return IncomeEntry.fromJson(row);
  }

  @override
  Future<IncomeEntry> recordIncome(IncomeEntry e,
      {required String tenantId, required String actorId}) async {
    // Mirror the server sequence as separate local+queue ops (FIFO per
    // entity preserves order; server triggers fire identically on sync).
    var row = await createIncome(e, tenantId: tenantId);
    row = await transitionIncome(row.id!, DocStatus.approved,
        tenantId: tenantId, actorId: actorId);
    row = await transitionIncome(row.id!, DocStatus.posted, tenantId: tenantId);
    return row;
  }

  // ── expenses (reads: remote) ──

  @override
  Future<List<ExpenseEntry>> getExpenses(
      {required String tenantId, int? limit}) async {
    return _fetchAll<ExpenseEntry>(
      (from, to) => _client
          .from('expenses')
          .select()
          .eq('tenant_id', tenantId)
          .isFilter('deleted_at', null)
          .order('expense_date', ascending: false)
          .range(from, to),
      ExpenseEntry.fromJson,
      maxRows: limit,
    );
  }

  @override
  Future<ExpenseEntry> createExpense(ExpenseEntry e,
      {required String tenantId}) async {
    return _save<ExpenseEntry>(
      table: 'expenses',
      id: _newId(),
      tenantId: tenantId,
      data: {...e.toJson(), 'status': DocStatus.draft.dbValue},
      fromData: ExpenseEntry.fromJson,
    );
  }

  @override
  Future<ExpenseEntry> transitionExpense(String id, DocStatus to,
      {required String tenantId, String? actorId}) async {
    final extra = to == DocStatus.approved && actorId != null
        ? {'approved_by': actorId}
        : null;
    final row = await _transition(
      table: 'expenses',
      id: id,
      tenantId: tenantId,
      to: to.dbValue,
      extra: extra,
    );
    return ExpenseEntry.fromJson(row);
  }

  @override
  Future<ExpenseEntry> recordExpense(ExpenseEntry e,
      {required String tenantId, required String actorId}) async {
    var row = await createExpense(e, tenantId: tenantId);
    row = await transitionExpense(row.id!, DocStatus.approved,
        tenantId: tenantId, actorId: actorId);
    row =
        await transitionExpense(row.id!, DocStatus.posted, tenantId: tenantId);
    return row;
  }

  // ── invoices (reads: remote) ──

  static const _invoiceSelect = '*, students!invoices_student_id_fkey(name)';

  @override
  Future<List<Invoice>> getInvoices(
      {required String tenantId,
      String? studentId,
      InvoiceStatus? status,
      int? limit}) async {
    return _fetchAll<Invoice>(
      (from, to) {
        var q = _client
            .from('invoices')
            .select(_invoiceSelect)
            .eq('tenant_id', tenantId)
            .isFilter('deleted_at', null);
        if (studentId != null) q = q.eq('student_id', studentId);
        if (status != null) q = q.eq('status', status.dbValue);
        return q.order('issue_date', ascending: false).range(from, to);
      },
      Invoice.fromJson,
      maxRows: limit,
    );
  }

  @override
  Future<Invoice> getInvoice(String id, {required String tenantId}) async {
    final res = await _client
        .from('invoices')
        .select(_invoiceSelect)
        .eq('tenant_id', tenantId)
        .isFilter('deleted_at', null)
        .eq('id', id)
        .single()
        .withNetworkTimeout();
    return Invoice.fromJson(res);
  }

  /// Creates an invoice (draft) with its line items, ATOMICALLY
  /// (REG-P2-043).
  ///
  /// Online path: a single `finance_create_invoice` RPC (migration 056)
  /// inserts the header + all items in ONE server transaction — a crash
  /// or a rejected item can never leave an orphan draft header. The
  /// call is idempotent on the client-generated invoice id: a retry
  /// (e.g. after a timeout) returns the already-created invoice instead
  /// of minting a second one. Like `fee_apply_payment` (048) this is a
  /// documented exception to the "sync engine is the only writer" rule:
  /// no generic queue op can express header+items atomically.
  ///
  /// Offline path: the header + every item + every queue row are written
  /// in ONE local Drift transaction, so a crash mid-loop rolls the whole
  /// invoice back — again, no orphan header. The queue then drains in
  /// FIFO order (header before items) exactly as before.
  ///
  /// On a timeout the RPC may have applied: the invoice is probed by id
  /// before falling back to the queue, so an applied invoice is returned
  /// instead of queued twice.
  @override
  Future<Invoice> createInvoice(Invoice inv, List<InvoiceItem> items,
      {required String tenantId}) async {
    if (items.isEmpty) {
      throw ArgumentError('createInvoice requires at least one item');
    }
    // One id for the whole attempt: the RPC, the timeout probe and the
    // offline queue entry all share it, so a retried attempt converges
    // instead of creating a second invoice.
    final invoiceId = _newId();
    try {
      final res = await _client.rpc('finance_create_invoice', params: {
        'p_tenant_id': tenantId,
        'p_invoice_id': invoiceId,
        'p_student_id': inv.studentId,
        'p_fee_structure_id': inv.feeStructureId,
        'p_billing_month': inv.billingMonth,
        'p_issue_date': inv.issueDate.toIso8601String().substring(0, 10),
        'p_due_date': inv.dueDate.toIso8601String().substring(0, 10),
        'p_tax_total_paisa': inv.taxTotal,
        'p_notes': inv.notes,
        'p_created_by': inv.createdBy,
        'p_items': [
          for (final item in items)
            {
              'id': _newId(),
              'fee_item_id': item.feeItemId,
              'description': item.description,
              'quantity': item.quantity,
              // Integer paisa in; the RPC converts to NUMERIC rupees.
              'unit_amount_paisa': item.unitAmount,
            },
        ],
      }).timeout(const Duration(seconds: 30));
      final invoice = Invoice.fromJson(res as Map<String, dynamic>);
      await _notifyInvoiceCreated(
        tenantId: tenantId,
        invoiceId: invoice.id ?? invoiceId,
        studentId: inv.studentId,
        totalPaisa: invoice.total,
      );
      return invoice;
    } catch (e) {
      // Web has no dart:io SocketException — isSocketOfflineError
      // classifies the browser fetch failure the same way.
      if (isSocketOfflineError(e)) {
        AppLogger()
            .warning('LocalFinanceRepository.createInvoice failed', error: e);
        // Definitely offline: queue atomically (below).
        return _createInvoiceOffline(inv, items,
            tenantId: tenantId, invoiceId: invoiceId);
      }
      if (e is! TimeoutException) rethrow;
      AppLogger()
          .warning('LocalFinanceRepository.createInvoice failed', error: e);
      // Ambiguous: the RPC may have applied. Probe by id first.
      try {
        final existing = await _client
            .from('invoices')
            .select(_invoiceSelect)
            .eq('tenant_id', tenantId)
            .isFilter('deleted_at', null)
            .eq('id', invoiceId)
            .maybeSingle()
            .timeout(const Duration(seconds: 15));
        if (existing != null) {
          return Invoice.fromJson(existing);
        }
      } catch (e) {
        AppLogger()
            .warning('LocalFinanceRepository.createInvoice failed', error: e);
        // Probe failed (offline) — fall through to the queue.
      }
      return _createInvoiceOffline(inv, items,
          tenantId: tenantId, invoiceId: invoiceId);
    }
  }

  /// Offline createInvoice: header + items + queue rows in ONE local
  /// transaction. Any failure rolls everything back — no orphan header,
  /// no half-queued items.
  Future<Invoice> _createInvoiceOffline(
    Invoice inv,
    List<InvoiceItem> items, {
    required String tenantId,
    required String invoiceId,
  }) async {
    final nowIso = _nowIso;
    final header = <String, dynamic>{
      ...inv.toJson(),
      'id': invoiceId,
      'tenant_id': tenantId,
      'status': InvoiceStatus.draft.dbValue,
    };
    final itemRows = <Map<String, dynamic>>[];
    for (final item in items) {
      itemRows.add({
        ...item.toJson(),
        'id': _newId(),
        'tenant_id': tenantId,
        'invoice_id': invoiceId,
      });
    }
    final headerRev =
        await SyncQueue.currentRevision(_db, 'invoices', tenantId, invoiceId);
    await _db.transaction(() async {
      await SyncEngine.writeLocalRow(
        _db,
        table: 'invoices',
        id: invoiceId,
        tenantId: tenantId,
        indexed: _indexedFor('invoices', header),
        data: header,
      );
      await SyncQueue.enqueue(
        _db,
        tenantId: tenantId,
        entity: 'invoices',
        entityId: invoiceId,
        operation: 'create',
        payload: {...header, 'updated_at': nowIso},
        baseRevision: headerRev,
      );
      for (final row in itemRows) {
        final itemId = row['id'] as String;
        await SyncEngine.writeLocalRow(
          _db,
          table: 'invoice_items',
          id: itemId,
          tenantId: tenantId,
          indexed: _indexedFor('invoice_items', row),
          data: row,
        );
        await SyncQueue.enqueue(
          _db,
          tenantId: tenantId,
          entity: 'invoice_items',
          entityId: itemId,
          operation: 'create',
          payload: {...row, 'updated_at': nowIso},
          baseRevision: 0,
        );
      }
    });
    _notify();
    final invoice = Invoice.fromJson(header);
    await _notifyInvoiceCreated(
      tenantId: tenantId,
      invoiceId: invoiceId,
      studentId: inv.studentId,
      totalPaisa: invoice.total,
    );
    return invoice;
  }

  /// Local-first notification — best-effort: a notification failure must
  /// never fail the financial write.
  Future<void> _notifyInvoiceCreated({
    required String tenantId,
    required String invoiceId,
    required String studentId,
    required int totalPaisa,
  }) async {
    try {
      await NotificationTriggers.onFeeInvoiceCreated(
        _db,
        tenantId: tenantId,
        invoiceId: invoiceId,
        studentId: studentId,
        // Notifications take display rupees (double); paisa converts at
        // this boundary only.
        amount: totalPaisa / 100,
      );
    } catch (e) {
      // Best-effort only — the financial write already succeeded, but the
      // missed notification should be visible in logs, not silent.
      AppLogger().warning(
        '[Finance] invoice-created notification failed',
        error: e,
      );
    }
  }

  @override
  Future<Invoice> transitionInvoice(String id, InvoiceStatus to,
      {required String tenantId}) async {
    final row = await _transition(
      table: 'invoices',
      id: id,
      tenantId: tenantId,
      to: to.dbValue,
    );
    return Invoice.fromJson(row);
  }

  @override
  Future<void> deleteInvoiceDraft(String id, {required String tenantId}) async {
    await _deleteDraft(table: 'invoices', id: id, tenantId: tenantId);
  }

  // ── payments (reads: remote) ──

  static const _paymentSelect = '*, students!payments_student_id_fkey(name)';

  @override
  Future<List<Payment>> getPayments(
      {required String tenantId, String? studentId, int? limit}) async {
    return _fetchAll<Payment>(
      (from, to) {
        var q = _client
            .from('payments')
            .select(_paymentSelect)
            .eq('tenant_id', tenantId)
            .isFilter('deleted_at', null);
        if (studentId != null) q = q.eq('student_id', studentId);
        return q.order('payment_date', ascending: false).range(from, to);
      },
      Payment.fromJson,
      maxRows: limit,
    );
  }

  @override
  Future<Payment> getPayment(String id, {required String tenantId}) async {
    final res = await _client
        .from('payments')
        .select(_paymentSelect)
        .eq('tenant_id', tenantId)
        .isFilter('deleted_at', null)
        .eq('id', id)
        .single()
        .withNetworkTimeout();
    return Payment.fromJson(res);
  }

  @override
  Future<Payment> recordPayment(Payment p,
      {required String tenantId, String? idempotencyKey}) async {
    // Idempotency: one key per logical attempt. A retry with the same key
    // (timeout, double-tap) finds the already-queued row and returns it —
    // no second payment, no double charge. The server enforces uniqueness
    // via ux_payments_idem (042) as the backstop.
    final key = idempotencyKey ?? _newId();
    final dup = await _findQueuedPaymentByKey(key, tenantId);
    if (dup != null) return dup;

    // 1. insert draft locally + enqueue. receipt_number arrives from the
    //    DB trigger on sync — it is NOT in the local model returned here.
    final row = await _save<Payment>(
      table: 'payments',
      id: _newId(),
      tenantId: tenantId,
      data: {
        ...p.toJson(),
        'status': DocStatus.draft.dbValue,
        'idempotency_key': key,
      },
      fromData: Payment.fromJson,
    );
    // 2. post locally + enqueue → when this op lands, the server trigger
    //    creates the ledger entry + allocation + invoice update, exactly
    //    as in the old direct-write flow.
    final posted = await _transition(
      table: 'payments',
      id: row.id!,
      tenantId: tenantId,
      to: DocStatus.posted.dbValue,
    );
    // Local-first notification — best-effort: a notification failure must
    // never fail the financial write.
    try {
      await NotificationTriggers.onPaymentReceived(
        _db,
        tenantId: tenantId,
        paymentId: row.id!,
        invoiceId: p.invoiceId,
        studentId: p.studentId ?? '',
        studentName: p.studentName,
        // Notifications take display rupees (double); paisa converts at
        // this boundary only.
        amount: p.amount / 100,
      );
    } catch (e) {
      // Best-effort only — the financial write already succeeded, but the
      // missed notification should be visible in logs, not silent.
      AppLogger().warning(
        '[Finance] payment-posted notification failed',
        error: e,
      );
    }
    return Payment.fromJson(posted);
  }

  @override
  Future<void> deletePaymentDraft(String id, {required String tenantId}) async {
    await _deleteDraft(table: 'payments', id: id, tenantId: tenantId);
  }

  @override
  Future<List<PaymentAllocation>> getAllocationsForPayment(String paymentId,
      {required String tenantId}) async {
    return _fetchAll<PaymentAllocation>(
      (from, to) => _client
          .from('payment_allocations')
          .select()
          .eq('tenant_id', tenantId)
          .isFilter('deleted_at', null)
          .eq('payment_id', paymentId)
          .range(from, to),
      PaymentAllocation.fromJson,
    );
  }

  // ── fee structures (reads: remote; no local write path in this phase) ──

  @override
  Future<List<FeeStructure>> getFeeStructures(
      {required String tenantId}) async {
    return _fetchAll<FeeStructure>(
      (from, to) => _client
          .from('fee_structures')
          .select()
          .eq('tenant_id', tenantId)
          .isFilter('deleted_at', null)
          .order('name')
          .range(from, to),
      FeeStructure.fromJson,
    );
  }

  @override
  Future<List<FeeItem>> getFeeItems(String structureId,
      {required String tenantId}) async {
    return _fetchAll<FeeItem>(
      (from, to) => _client
          .from('fee_items')
          .select()
          .eq('tenant_id', tenantId)
          .isFilter('deleted_at', null)
          .eq('fee_structure_id', structureId)
          .order('name')
          .range(from, to),
      FeeItem.fromJson,
    );
  }
}
