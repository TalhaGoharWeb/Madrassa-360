// Finance money-stack unification — unit tests (Wave 3, W3A).
//
// Covers the client-side contracts of REG-P2-021/022/024/025/043 and
// REG-P3-038:
//   * integer-paisa model round-trips (REG-P2-022): server NUMERIC rupees
//     in -> int paisa in the model -> NUMERIC rupees out on the wire,
//     with no double rounding;
//   * Payment.toJson carries invoice_id (REG-P2-024 link);
//   * InvoiceItem builds without any invoice id (REG-P3-038 — no
//     placeholder '');
//   * createInvoice atomicity (REG-P2-043) against a hand-written fake
//     Supabase client: server rejection leaves no orphan header, the
//     offline path queues header + items in one local transaction, and
//     a timeout after apply resolves via the probe instead of queuing
//     twice.
//
// The fake is a test double in the repo's established style (cf.
// _FakeFeeSupabaseClient in fee_payment_hardening_test.dart), not mock
// data: it exercises the REAL LocalFinanceRepository.createInvoice code
// path. Server-side atomicity itself (one transaction, rollback on a
// bad item) is verified by test/db/11_finance_create_invoice_056.sql
// against a live database — it cannot be meaningfully mocked.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/data/local/app_database.dart';
import 'package:madrasa_360/data/models/finance.dart';
import 'package:madrasa_360/data/repositories/finance_repository.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  group('integer paisa model round-trips (REG-P2-022)', () {
    test('Invoice: NUMERIC rupees in -> int paisa -> rupees out', () {
      final inv = Invoice.fromJson({
        'id': 'inv-1',
        'tenant_id': 't1',
        'student_id': 's1',
        'issue_date': '2026-09-01',
        'due_date': '2026-09-30',
        'subtotal': 5000,
        'discount_total': 500,
        'tax_total': 0,
        'total': 4500,
        'amount_paid': 2000,
        'balance_due': 2500,
        'status': 'partially_paid',
      });
      expect(inv.subtotal, 500000);
      expect(inv.discountTotal, 50000);
      expect(inv.taxTotal, 0);
      expect(inv.total, 450000);
      expect(inv.amountPaid, 200000);
      expect(inv.balanceDue, 250000);
      // toJson only carries client-writable money (tax_total) — as
      // rupees, so the NUMERIC column stores the same value.
      expect(inv.toJson()['tax_total'], 0.0);
    });

    test('fractional rupees convert exactly, no double rounding', () {
      final p = Payment.fromJson({
        'tenant_id': 't1',
        'amount': 1234.56,
        'payment_date': '2026-09-04',
      });
      expect(p.amount, 123456);
      // Back to the wire as the exact decimal, not 1234.55999...
      expect(p.toJson()['amount'], 1234.56);

      final odd = Payment.fromJson({
        'tenant_id': 't1',
        'amount': 0.29,
        'payment_date': '2026-09-04',
      });
      expect(odd.amount, 29);
      expect(odd.toJson()['amount'], 0.29);
    });

    test('integer JSON numbers convert too (NUMERIC 1000.00 may arrive bare)',
        () {
      final entry = LedgerTransaction.fromJson({
        'tenant_id': 't1',
        'entry_date': '2026-09-05',
        'kind': 'income',
        'amount': 1000,
      });
      expect(entry.amount, 100000);
      expect(entry.toJson()['amount'], 1000.0);
    });

    test('every money model round-trips through paisa', () {
      final account = Account.fromJson({
        'tenant_id': 't1',
        'code': '1000',
        'name': 'Cash',
        'opening_balance': 250.75,
      });
      expect(account.openingBalance, 25075);
      expect(account.toJson()['opening_balance'], 250.75);

      final income = IncomeEntry.fromJson({
        'tenant_id': 't1',
        'amount': 100.10,
        'received_date': '2026-09-01',
      });
      expect(income.amount, 10010);

      final expense = ExpenseEntry.fromJson({
        'tenant_id': 't1',
        'category': 'بجلی',
        'amount': 999.99,
        'expense_date': '2026-09-01',
      });
      expect(expense.amount, 99999);

      final feeItem = FeeItem.fromJson({
        'tenant_id': 't1',
        'fee_structure_id': 'fs-1',
        'name': 'Tuition',
        'amount': 1500,
      });
      expect(feeItem.amount, 150000);
      expect(feeItem.toJson()['amount'], 1500.0);

      final item = InvoiceItem.fromJson({
        'tenant_id': 't1',
        'invoice_id': 'inv-1',
        'description': 'Tuition',
        'quantity': 1.5,
        'unit_amount': 200,
        'line_total': 300,
      });
      expect(item.unitAmount, 20000);
      expect(item.lineTotal, 30000);
      expect(item.quantity, 1.5);
      expect(item.toJson()['unit_amount'], 200.0);

      final alloc = PaymentAllocation.fromJson({
        'tenant_id': 't1',
        'payment_id': 'pay-1',
        'invoice_id': 'inv-1',
        'amount': 750.25,
      });
      expect(alloc.amount, 75025);

      final refund = Refund.fromJson({
        'tenant_id': 't1',
        'payment_id': 'pay-1',
        'amount': 50,
        'reason': 'overpaid',
        'refund_date': '2026-09-02',
      });
      expect(refund.amount, 5000);
    });

    test('documented non-money doubles stay double (REG-P2-022)', () {
      // quantity is a count, Discount.value is rupees-or-percent by
      // kind, discountPercent is a percent — none of them is money.
      const item = InvoiceItem(
        tenantId: 't1',
        description: 'Tuition',
        quantity: 1.5,
        unitAmount: 20000,
      );
      expect(item.quantity, 1.5);

      const discount = Discount(
        tenantId: 't1',
        discountType: DiscountKind.percentage,
        value: 10.5,
      );
      expect(discount.value, 10.5);

      final scholarship = Scholarship(
        tenantId: 't1',
        studentId: 's1',
        name: 'Hifz merit',
        discountPercent: 50,
        startDate: DateTime(2026, 4, 1),
      );
      expect(scholarship.discountPercent, 50);
    });
  });

  group('invoice linking through the model (REG-P2-024 / REG-P3-038)', () {
    test('Payment.toJson carries invoice_id when linked', () {
      final p = Payment(
        tenantId: 't1',
        studentId: 's1',
        invoiceId: 'inv-9',
        amount: 100000,
        paymentDate: DateTime(2026, 9, 4),
      );
      expect(p.toJson()['invoice_id'], 'inv-9');
    });

    test('Payment.toJson omits invoice_id when unlinked', () {
      final p = Payment(
        tenantId: 't1',
        studentId: 's1',
        amount: 100000,
        paymentDate: DateTime(2026, 9, 4),
      );
      expect(p.toJson().containsKey('invoice_id'), isFalse);
    });

    test('InvoiceItem builds with no invoice id and no placeholder', () {
      const item = InvoiceItem(
        tenantId: 't1',
        description: 'Tuition',
        unitAmount: 50000,
      );
      expect(item.invoiceId, isNull);
      // No 'invoice_id' key at all — never a fake '' id on the wire.
      expect(item.toJson().containsKey('invoice_id'), isFalse);
      expect(
          InvoiceItem.fromJson({
            'tenant_id': 't1',
            'description': 'Tuition',
            'unit_amount': 500,
          }).invoiceId,
          isNull);
    });
  });

  group('atomic createInvoice (REG-P2-043)', () {
    const tenantId = 'tenant-1';
    const studentId = 'student-1';

    AppDatabase openDb() {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      return db;
    }

    LocalFinanceRepository repo(
      _FakeFinanceSupabaseClient fake,
      AppDatabase db,
    ) =>
        LocalFinanceRepository(db, null, client: fake);

    Invoice invoice() => Invoice(
          tenantId: tenantId,
          studentId: studentId,
          issueDate: DateTime(2026, 9, 1),
          dueDate: DateTime(2026, 9, 30),
          createdBy: 'user-1',
        );

    List<InvoiceItem> items() => const [
          InvoiceItem(
            tenantId: tenantId,
            description: 'Tuition',
            unitAmount: 50000,
          ),
          InvoiceItem(
            tenantId: tenantId,
            description: 'Exam fee',
            unitAmount: 25000,
          ),
        ];

    Future<int> count(AppDatabase db, String sql) async {
      final rows = await db.customSelect(sql).get();
      return (rows.first.data.values.first as num).toInt();
    }

    Future<int> queueCount(AppDatabase db) =>
        count(db, 'SELECT COUNT(*) FROM sync_queue');

    test('online: RPC creates header + items, nothing queued', () async {
      final fake = _FakeFinanceSupabaseClient();
      final db = openDb();
      final r = repo(fake, db);

      final created =
          await r.createInvoice(invoice(), items(), tenantId: tenantId);

      // Server-computed totals come back in paisa.
      expect(created.total, 75000);
      expect(created.balanceDue, 75000);
      expect(created.status, InvoiceStatus.draft);
      expect(created.invoiceNumber, isNotEmpty);
      // The RPC received integer paisa, not doubles.
      final params = fake.lastParams!;
      expect(params['p_tax_total_paisa'], 0);
      final rpcItems = params['p_items'] as List;
      expect(rpcItems, hasLength(2));
      expect(rpcItems[0]['unit_amount_paisa'], 50000);
      expect(rpcItems[1]['unit_amount_paisa'], 25000);
      // Online path does not touch the queue or local rows.
      expect(await queueCount(db), 0);
      expect(await count(db, 'SELECT COUNT(*) FROM invoices'), 0);
      expect(fake.invoices, hasLength(1));
    });

    test('server rejection: no orphan header, nothing queued', () async {
      final fake = _FakeFinanceSupabaseClient()..rejectItems = true;
      final db = openDb();
      final r = repo(fake, db);

      await expectLater(
        () => r.createInvoice(invoice(), items(), tenantId: tenantId),
        throwsA(isA<Exception>()),
      );

      // The old loop would have left a draft header behind; the atomic
      // RPC leaves nothing at all — no queue row, no local row, no
      // server row.
      expect(await queueCount(db), 0);
      expect(await count(db, 'SELECT COUNT(*) FROM invoices'), 0);
      expect(await count(db, 'SELECT COUNT(*) FROM invoice_items'), 0);
      expect(fake.invoices, isEmpty);
    });

    test('offline: header + items queued atomically, one transaction',
        () async {
      final fake = _FakeFinanceSupabaseClient()
        ..throwError = const SocketException('offline')
        ..throwSocketAlways = true;
      final db = openDb();
      final r = repo(fake, db);

      final created =
          await r.createInvoice(invoice(), items(), tenantId: tenantId);

      // Header + 2 items + their queue rows, all present together.
      expect(await queueCount(db), 3);
      expect(await count(db, 'SELECT COUNT(*) FROM invoices'), 1);
      expect(await count(db, 'SELECT COUNT(*) FROM invoice_items'), 2);
      // Every queued item points at the real header id — no placeholder.
      final payloads = await db
          .customSelect(
            "SELECT payload_json FROM sync_queue WHERE entity = 'invoice_items'",
          )
          .get();
      expect(payloads, hasLength(2));
      for (final row in payloads) {
        final m = jsonDecode(row.data['payload_json'] as String)
            as Map<String, dynamic>;
        expect(m['invoice_id'], created.id);
        expect(m['invoice_id'], isNotEmpty);
      }
      // Wire amounts are rupees doubles (NUMERIC columns), converted
      // from paisa at the toJson boundary.
      final first = jsonDecode(payloads.first.data['payload_json'] as String)
          as Map<String, dynamic>;
      expect(first['unit_amount'], 500.0);
    });

    test('timeout after apply resolves via the probe (no double queue)',
        () async {
      final fake = _FakeFinanceSupabaseClient()
        ..throwError = TimeoutException('lost response')
        ..throwOnRpcCall = 1
        ..insertBeforeThrow = true;
      final db = openDb();
      final r = repo(fake, db);

      final created =
          await r.createInvoice(invoice(), items(), tenantId: tenantId);

      expect(created.id, fake.invoices.single['id']);
      expect(created.total, 75000);
      // The probe found the applied invoice: nothing queued.
      expect(await queueCount(db), 0);
      expect(fake.invoices, hasLength(1));
    });

    test('timeout without apply falls back to the queue', () async {
      final fake = _FakeFinanceSupabaseClient()
        ..throwError = TimeoutException('lost response')
        ..throwOnRpcCall = 1
        ..insertBeforeThrow = false;
      final db = openDb();
      final r = repo(fake, db);

      final created =
          await r.createInvoice(invoice(), items(), tenantId: tenantId);

      expect(created.id, isNotEmpty);
      expect(await queueCount(db), 3);
      expect(fake.invoices, isEmpty);
    });

    test('empty items are rejected before any write', () async {
      final fake = _FakeFinanceSupabaseClient();
      final db = openDb();
      final r = repo(fake, db);

      await expectLater(
        () => r.createInvoice(invoice(), const [], tenantId: tenantId),
        throwsA(isA<ArgumentError>()),
      );
      expect(fake.rpcCalls, 0);
      expect(await queueCount(db), 0);
    });
  });
}

/// Fake Supabase client serving only the `finance_create_invoice` RPC
/// and the invoice timeout-probe — never the network.
class _FakeFinanceSupabaseClient extends SupabaseClient {
  _FakeFinanceSupabaseClient() : super('http://localhost:54321', 'test-key');

  /// Invoices the fake "server" holds, in server shape (NUMERIC rupees).
  final List<Map<String, dynamic>> invoices = [];

  /// Params of the most recent RPC call, for assertions.
  Map<String, dynamic>? lastParams;

  /// RPC calls made (all functions).
  int rpcCalls = 0;

  /// When true, the RPC rejects the items (server validation failure).
  bool rejectItems = false;

  /// When > 0, the Nth RPC call throws [throwError] instead of applying.
  int throwOnRpcCall = 0;

  /// When true, EVERY RPC call throws [throwError] (offline retries).
  bool throwSocketAlways = false;

  /// Error to throw; null means "never throw".
  Object? throwError;

  /// When throwing a [TimeoutException], insert the invoice first: the
  /// server applied it, then the response was lost (ambiguous). When
  /// false, the request never reached the server (not applied).
  bool insertBeforeThrow = false;

  @override
  PostgrestFilterBuilder<T> rpc<T>(
    String fn, {
    Map<String, dynamic>? params,
    // ignore: avoid_annotating_with_dynamic — must match SupabaseClient.rpc.
    dynamic get = false,
  }) {
    return _FakeRpcResult(() => _runRpc(fn, params))
        as PostgrestFilterBuilder<T>;
  }

  @override
  SupabaseQueryBuilder from(String table) {
    if (table != 'invoices') {
      throw StateError('fake client only serves the invoices table: $table');
    }
    return _FakeInvoicesQuery(this, table);
  }

  Future<dynamic> _runRpc(String fn, Map<String, dynamic>? params) async {
    if (fn != 'finance_create_invoice') {
      throw StateError('unexpected RPC: $fn');
    }
    rpcCalls++;
    lastParams = params;
    final p = params!;
    if (throwError != null &&
        (throwSocketAlways || rpcCalls == throwOnRpcCall)) {
      if (throwError is TimeoutException && insertBeforeThrow) {
        _insertInvoice(p);
      }
      throw throwError!;
    }
    if (rejectItems) {
      throw Exception('finance_create_invoice: item description is required');
    }
    return _insertInvoice(p);
  }

  /// Mirrors the 056 contract: idempotent on p_invoice_id, totals
  /// recomputed server-side, invoice number minted.
  Map<String, dynamic> _insertInvoice(Map<String, dynamic> p) {
    final id = p['p_invoice_id'] as String;
    for (final row in invoices) {
      if (row['id'] == id) return row; // retried attempt: original row
    }
    final items = (p['p_items'] as List).cast<Map<String, dynamic>>();
    var subtotal = 0.0;
    for (final item in items) {
      subtotal += ((item['quantity'] as num?) ?? 1) *
          (item['unit_amount_paisa'] as num) /
          100;
    }
    final tax = (p['p_tax_total_paisa'] as num) / 100;
    final total = subtotal + tax;
    final row = <String, dynamic>{
      'id': id,
      'tenant_id': p['p_tenant_id'],
      'student_id': p['p_student_id'],
      'fee_structure_id': p['p_fee_structure_id'],
      'billing_month': p['p_billing_month'],
      'invoice_number': 'INV-2026-000001',
      'issue_date': p['p_issue_date'],
      'due_date': p['p_due_date'],
      'subtotal': subtotal,
      'discount_total': 0,
      'tax_total': tax,
      'total': total,
      'amount_paid': 0,
      'balance_due': total,
      'status': 'draft',
      'notes': p['p_notes'],
      'created_by': p['p_created_by'],
    };
    invoices.add(row);
    return row;
  }

  /// The timeout-ambiguity probe: find the invoice matching the recorded
  /// `eq` filters, or null.
  Map<String, dynamic>? findInvoice(Map<String, Object> filters) {
    for (final row in invoices) {
      var match = true;
      for (final filter in filters.entries) {
        if (row[filter.key] != filter.value) {
          match = false;
          break;
        }
      }
      if (match) return row;
    }
    return null;
  }
}

/// A postgrest builder that never touches the network: awaiting it runs
/// the canned [_run] instead. `PostgrestBuilder.timeout` delegates to
/// `then`, so overriding `then` covers both `await` and `.timeout(...)`.
class _FakeRpcResult extends PostgrestFilterBuilder<dynamic> {
  _FakeRpcResult(this._run)
      : super(PostgrestBuilder<dynamic, dynamic, dynamic>(
          url: Uri.parse(
              'http://localhost:54321/rest/v1/rpc/finance_create_invoice'),
          headers: const {},
        ));

  final Future<dynamic> Function() _run;

  @override
  Future<U> then<U>(
    FutureOr<U> Function(dynamic value) onValue, {
    Function? onError,
  }) =>
      _run().then(onValue, onError: onError);
}

class _FakeInvoicesQuery extends SupabaseQueryBuilder {
  _FakeInvoicesQuery(this._client, String table)
      : super(
          'http://localhost:54321/rest/v1/$table',
          RealtimeClient('ws://localhost:54321/realtime/v1'),
          schema: 'public',
          table: table,
          incrementId: 1,
          isolate: null,
        );

  final _FakeFinanceSupabaseClient _client;

  @override
  PostgrestFilterBuilder<PostgrestList> select([String columns = '*']) =>
      _FakeInvoicesFilter(_client);
}

/// Records the `eq` filters and answers `maybeSingle()` from the fake's
/// in-memory store — never from the network.
class _FakeInvoicesFilter extends PostgrestFilterBuilder<PostgrestList> {
  _FakeInvoicesFilter(this._client)
      : super(PostgrestBuilder<PostgrestList, PostgrestList, PostgrestList>(
          url: Uri.parse('http://localhost:54321/rest/v1/invoices'),
          headers: const {},
        ));

  final _FakeFinanceSupabaseClient _client;
  final Map<String, Object> _filters = {};

  @override
  PostgrestFilterBuilder<PostgrestList> eq(String column, Object value) {
    _filters[column] = value;
    return this;
  }

  @override
  PostgrestFilterBuilder<PostgrestList> isFilter(String column, bool? value) {
    // Wave B: reads exclude soft-deleted rows; fake rows have no
    // deleted_at, so the IS NULL filter always matches.
    return this;
  }

  @override
  PostgrestTransformBuilder<PostgrestMap?> maybeSingle() =>
      _FakeSingleResult(_client, _filters);
}

class _FakeSingleResult extends PostgrestTransformBuilder<PostgrestMap?> {
  _FakeSingleResult(this._client, this._filters)
      : super(PostgrestBuilder<PostgrestMap?, PostgrestMap?, PostgrestMap?>(
          url: Uri.parse('http://localhost:54321/rest/v1/invoices'),
          headers: const {},
        ));

  final _FakeFinanceSupabaseClient _client;
  final Map<String, Object> _filters;

  @override
  Future<U> then<U>(
    FutureOr<U> Function(PostgrestMap? value) onValue, {
    Function? onError,
  }) =>
      Future<Map<String, dynamic>?>.value(
        _client.findInvoice(_filters),
      ).then(onValue, onError: onError);
}
