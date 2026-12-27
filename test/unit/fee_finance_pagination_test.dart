/// Remote fee/finance list reads must page past PostgREST's 1,000-row
/// silent truncation (REG-P2-041).
///
/// The fake below is a test double in the repo's established style (cf.
/// `_FakeFeeSupabaseClient` in `fee_payment_hardening_test.dart`): it
/// implements the REAL PostgREST contract against in-memory tables —
/// a response WITHOUT a `Range` is capped at 1,000 rows, WITH a `Range`
/// it returns exactly that inclusive slice — so the REAL
/// `LocalFeeRepository` / `LocalFinanceRepository` read paths are
/// exercised, including their `.range()` paging loop, without a live
/// database.
///
/// Proves: a >1,000-row list is returned IN FULL where completeness
/// is the contract (1,200 payments, 1,050 invoices, per-student /
/// per-month fees), the fee register is a bounded newest window
/// (Wave G — never the full history), a `getLedger(limit: 1500)`
/// above the cap
/// returns all 1,500 rows, and the explicit default `limit: 200` is
/// still honoured as an honest caller cap.

import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/data/local/app_database.dart';
import 'package:madrasa_360/data/repositories/fee_repository.dart';
import 'package:madrasa_360/data/repositories/finance_repository.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _tenant = 't1';

AppDatabase _openDb() {
  final db = AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  return db;
}

void main() {
  group('fake PostgREST enforces the 1,000-row cap (simulation check)', () {
    test('a range-less read is truncated at 1,000 rows', () async {
      final fake = _FakePagedSupabaseClient();
      fake.tables['fees'] = [
        for (var i = 0; i < 2501; i++) _feeRow(i),
      ];
      // Raw read with no .range() — the old repository code path.
      final rows = await fake
          .from('fees')
          .select()
          .eq('tenant_id', _tenant)
          .order('due_date', ascending: false);
      expect(rows, hasLength(1000));
    });

    test('a ranged read returns exactly the requested slice', () async {
      final fake = _FakePagedSupabaseClient();
      fake.tables['fees'] = [
        for (var i = 0; i < 2501; i++) _feeRow(i),
      ];
      final rows = await fake
          .from('fees')
          .select()
          .eq('tenant_id', _tenant)
          .order('due_date', ascending: false)
          .range(1000, 1499);
      expect(rows, hasLength(500));
      expect(fake.rangesRequested['fees'], [
        (1000, 1499),
      ]);
    });
  });

  group('LocalFeeRepository reads page past the cap (REG-P2-041)', () {
    test('getAllFees is the bounded register window, not full history',
        () async {
      final fake = _FakePagedSupabaseClient();
      fake.tables['fees'] = [
        for (var i = 0; i < 2501; i++) _feeRow(i),
        for (var i = 0; i < 5; i++) _feeRow(i, tenantId: 'other-tenant'),
      ];
      final repo = LocalFeeRepository(_openDb(), null, client: fake);

      final fees = await repo.getAllFees(tenantId: _tenant);

      // Wave G: newest feeRegisterLimit rows only (hasMore is
      // surfaced by getFeeRegister; see wave_g_scale_test).
      expect(fees, hasLength(feeRegisterLimit));
      expect(fees.every((f) => f.tenantId == _tenant), isTrue);
      // One 500-row page + the 1-row hasMore sentinel.
      expect(fake.rangesRequested['fees'], [
        (0, 499),
        (500, 500),
      ]);
    });

    test('getFeesByStudent returns all 1,100 rows for that student', () async {
      final fake = _FakePagedSupabaseClient();
      fake.tables['fees'] = [
        for (var i = 0; i < 1100; i++) _feeRow(i, studentId: 'stu-A'),
        for (var i = 0; i < 50; i++) _feeRow(i, studentId: 'stu-B'),
      ];
      final repo = LocalFeeRepository(_openDb(), null, client: fake);

      final fees = await repo.getFeesByStudent('stu-A', tenantId: _tenant);

      expect(fees, hasLength(1100));
      expect(fees.every((f) => f.studentId == 'stu-A'), isTrue);
      // First page + one parallel speculative batch of 4.
      expect(fake.rangesRequested['fees']!.length, 5);
    });

    test('getFeesByMonth returns all 1,050 rows for that month', () async {
      final fake = _FakePagedSupabaseClient();
      fake.tables['fees'] = [
        for (var i = 0; i < 1050; i++) _feeRow(i, month: '2026-01'),
        for (var i = 0; i < 30; i++) _feeRow(i, month: '2026-02'),
      ];
      final repo = LocalFeeRepository(_openDb(), null, client: fake);

      final fees = await repo.getFeesByMonth('2026-01', tenantId: _tenant);

      expect(fees, hasLength(1050));
      expect(fees.every((f) => f.month == '2026-01'), isTrue);
    });
  });

  group('LocalFinanceRepository reads page past the cap (REG-P2-041)', () {
    test('getPayments returns all 1,200 rows', () async {
      final fake = _FakePagedSupabaseClient();
      fake.tables['payments'] = [
        for (var i = 0; i < 1200; i++) _paymentRow(i),
      ];
      final repo = LocalFinanceRepository(_openDb(), null, client: fake);

      final payments = await repo.getPayments(tenantId: _tenant);

      expect(payments, hasLength(1200));
      expect(payments.map((p) => p.id).toSet(), hasLength(1200));
      // First page + one parallel speculative batch of 4.
      expect(fake.rangesRequested['payments']!.length, 5);
    });

    test('getInvoices honours the student filter across pages', () async {
      final fake = _FakePagedSupabaseClient();
      fake.tables['invoices'] = [
        for (var i = 0; i < 1050; i++) _invoiceRow(i, studentId: 'stu-A'),
        for (var i = 0; i < 40; i++) _invoiceRow(i, studentId: 'stu-B'),
      ];
      final repo = LocalFinanceRepository(_openDb(), null, client: fake);

      final invoices = await repo.getInvoices(
        tenantId: _tenant,
        studentId: 'stu-A',
      );

      expect(invoices, hasLength(1050));
      expect(invoices.every((v) => v.studentId == 'stu-A'), isTrue);
    });

    test(
        'getLedger(limit: 1500) returns all 1,500 rows — cap is the '
        'caller limit, not the 1,000-row server cap', () async {
      final fake = _FakePagedSupabaseClient();
      fake.tables['transactions'] = [
        for (var i = 0; i < 1500; i++) _ledgerRow(i),
      ];
      final repo = LocalFinanceRepository(_openDb(), null, client: fake);

      final rows = await repo.getLedger(tenantId: _tenant, limit: 1500);

      expect(rows, hasLength(1500));
      expect(fake.rangesRequested['transactions'], [
        (0, 499),
        (500, 999),
        (1000, 1499),
      ]);
    });

    test('getLedger() default limit 200 is honoured as an explicit cap',
        () async {
      final fake = _FakePagedSupabaseClient();
      fake.tables['transactions'] = [
        for (var i = 0; i < 500; i++) _ledgerRow(i),
      ];
      final repo = LocalFinanceRepository(_openDb(), null, client: fake);

      final rows = await repo.getLedger(tenantId: _tenant);

      expect(rows, hasLength(200));
      expect(fake.rangesRequested['transactions'], [
        (0, 199),
      ]);
    });

    test('getAccounts / getIncome / getExpenses page past the cap', () async {
      final fake = _FakePagedSupabaseClient();
      fake.tables['accounts'] = [
        for (var i = 0; i < 1050; i++) _accountRow(i),
      ];
      fake.tables['income'] = [
        for (var i = 0; i < 1050; i++) _incomeRow(i),
      ];
      fake.tables['expenses'] = [
        for (var i = 0; i < 1050; i++) _expenseRow(i),
      ];
      final repo = LocalFinanceRepository(_openDb(), null, client: fake);

      expect((await repo.getAccounts(tenantId: _tenant)), hasLength(1050));
      expect((await repo.getIncome(tenantId: _tenant)), hasLength(1050));
      expect((await repo.getExpenses(tenantId: _tenant)), hasLength(1050));
    });

    test(
        'getAllocationsForPayment / getFeeStructures / getFeeItems '
        'return full lists', () async {
      final fake = _FakePagedSupabaseClient();
      fake.tables['payment_allocations'] = [
        for (var i = 0; i < 1050; i++) _allocationRow(i),
      ];
      fake.tables['fee_structures'] = [
        for (var i = 0; i < 3; i++) _feeStructureRow(i),
      ];
      fake.tables['fee_items'] = [
        for (var i = 0; i < 5; i++) _feeItemRow(i, structureId: 'fs-0'),
        for (var i = 0; i < 2; i++) _feeItemRow(i, structureId: 'fs-1'),
      ];
      final repo = LocalFinanceRepository(_openDb(), null, client: fake);

      final allocations = await repo.getAllocationsForPayment(
        'pay-1',
        tenantId: _tenant,
      );
      expect(allocations, hasLength(1050));
      expect(allocations.every((a) => a.paymentId == 'pay-1'), isTrue);

      final structures = await repo.getFeeStructures(tenantId: _tenant);
      expect(structures, hasLength(3));

      final items = await repo.getFeeItems('fs-0', tenantId: _tenant);
      expect(items, hasLength(5));
      expect(items.every((it) => it.feeStructureId == 'fs-0'), isTrue);
    });
  });
}

// ─────────────────────────────────────────────
// Fake PostgREST server (REG-P2-041 test double)
// ─────────────────────────────────────────────

/// In-memory tables + the real PostgREST response contract: a read with
/// no `Range` is capped at 1,000 rows; a read with a `Range` returns
/// exactly that inclusive slice (after `eq` filters and `order`).
class _FakePagedSupabaseClient extends SupabaseClient {
  _FakePagedSupabaseClient() : super('http://localhost:54321', 'test-key');

  /// table -> rows, in server shape.
  final Map<String, List<Map<String, dynamic>>> tables = {};

  /// Every (from, to) range requested, per table, in call order.
  final Map<String, List<(int, int)>> rangesRequested = {};

  @override
  SupabaseQueryBuilder from(String table) => _FakePagedQuery(this, table);
}

class _FakePagedQuery extends SupabaseQueryBuilder {
  _FakePagedQuery(this._client, this._table)
      : super(
          'http://localhost:54321/rest/v1/$_table',
          RealtimeClient('ws://localhost:54321/realtime/v1'),
          schema: 'public',
          table: _table,
          incrementId: 1,
          isolate: null,
        );

  final _FakePagedSupabaseClient _client;
  final String _table;

  @override
  PostgrestFilterBuilder<PostgrestList> select([String columns = '*']) =>
      _FakePagedFilter(_client, _table);
}

/// Records the `eq` filters, `order` keys and `range`, then answers
/// from the fake's in-memory store — never from the network. A test
/// double: eq/order/range record state on purpose, like the real
/// builder records query params.
// ignore: must_be_immutable
class _FakePagedFilter extends PostgrestFilterBuilder<PostgrestList> {
  _FakePagedFilter(this._client, this._table)
      : super(PostgrestBuilder<PostgrestList, PostgrestList, PostgrestList>(
          url: Uri.parse('http://localhost:54321/rest/v1/$_table'),
          headers: const {},
        ));

  final _FakePagedSupabaseClient _client;
  final String _table;
  final Map<String, Object> _filters = {};
  final Set<String> _isNull = {};
  final Map<String, List<Object?>> _inFilters = {};
  final List<({String column, bool ascending})> _orders = [];
  int? _rangeFrom;
  int? _rangeTo;

  @override
  PostgrestFilterBuilder<PostgrestList> eq(String column, Object value) {
    _filters[column] = value;
    return this;
  }

  @override
  PostgrestFilterBuilder<PostgrestList> isFilter(String column, bool? value) {
    if (value == null) _isNull.add(column);
    return this;
  }

  @override
  PostgrestFilterBuilder<PostgrestList> inFilter(
      String column, List<Object?> values) {
    _inFilters[column] = values;
    return this;
  }

  @override
  PostgrestTransformBuilder<PostgrestList> order(
    String column, {
    // Matches postgrest 2.6.0: the default is descending.
    bool ascending = false,
    bool nullsFirst = false,
    String? referencedTable,
  }) {
    _orders.add((column: column, ascending: ascending));
    return this;
  }

  @override
  PostgrestTransformBuilder<PostgrestList> range(
    int from,
    int to, {
    String? referencedTable,
  }) {
    _rangeFrom = from;
    _rangeTo = to;
    return this;
  }

  @override
  Future<U> then<U>(
    FutureOr<U> Function(PostgrestList value) onValue, {
    Function? onError,
  }) =>
      Future<PostgrestList>.value(_run()).then(onValue, onError: onError);

  PostgrestList _run() {
    var out =
        (_client.tables[_table] ?? const <Map<String, dynamic>>[]).where((row) {
      for (final filter in _filters.entries) {
        if (row[filter.key] != filter.value) return false;
      }
      for (final column in _isNull) {
        if (row[column] != null) return false;
      }
      for (final filter in _inFilters.entries) {
        if (!filter.value.contains(row[filter.key])) return false;
      }
      return true;
    }).toList();
    // PostgREST applies order keys in call order; sorting in reverse
    // makes the first key dominate.
    for (final o in _orders.reversed) {
      out.sort((a, b) {
        final cmp = _compareValues(a[o.column], b[o.column]);
        return o.ascending ? cmp : -cmp;
      });
    }
    if (_rangeFrom != null && _rangeTo != null) {
      _client.rangesRequested
          .putIfAbsent(_table, () => [])
          .add((_rangeFrom!, _rangeTo!));
      if (out.isEmpty || _rangeFrom! >= out.length) {
        return <Map<String, dynamic>>[];
      }
      final from = _rangeFrom!;
      final to = _rangeTo!.clamp(from, out.length - 1);
      return out.sublist(from, to + 1);
    }
    // No Range: the PostgREST 1,000-row cap.
    return out.take(1000).toList();
  }
}

int _compareValues(Object? a, Object? b) {
  if (a == null && b == null) return 0;
  if (a == null) return -1;
  if (b == null) return 1;
  if (a is Comparable && b is Comparable) {
    try {
      return a.compareTo(b);
    } catch (_) {
      return 0;
    }
  }
  return a.toString().compareTo(b.toString());
}

// ─────────────────────────────────────────────
// Fake rows, in server shape
// ─────────────────────────────────────────────

String _day(int i) => (i % 28 + 1).toString().padLeft(2, '0');

Map<String, dynamic> _feeRow(
  int i, {
  String tenantId = _tenant,
  String studentId = 'stu-1',
  String month = '2026-01',
}) =>
    {
      'id': 'fee-$i',
      'tenant_id': tenantId,
      'student_id': studentId,
      'month': month,
      'amount_due': 1000.0,
      'amount_paid': 0.0,
      'due_date': '2026-01-${_day(i)}',
      'paid_date': null,
      'status': 'pending',
      'students': {'name': 'Student $i', 'roll_no': '$i'},
    };

Map<String, dynamic> _paymentRow(int i) => {
      'id': 'pay-$i',
      'tenant_id': _tenant,
      'student_id': 'stu-1',
      'amount': 500.0,
      'payment_date': '2026-01-${_day(i)}',
      'method': 'cash',
      'status': 'posted',
      'students': {'name': 'Student 1'},
    };

Map<String, dynamic> _invoiceRow(int i, {String studentId = 'stu-1'}) => {
      'id': 'inv-$i',
      'tenant_id': _tenant,
      'student_id': studentId,
      'issue_date': '2026-01-${_day(i)}',
      'due_date': '2026-01-31',
      'status': 'draft',
      'subtotal': 1000.0,
      'discount_total': 0,
      'tax_total': 0,
      'total': 1000.0,
      'amount_paid': 0,
      'balance_due': 1000.0,
      'students': {'name': 'Student 1'},
    };

Map<String, dynamic> _ledgerRow(int i) => {
      'id': 'txn-$i',
      'tenant_id': _tenant,
      'entry_date': '2026-01-${_day(i)}',
      'created_at': '2026-01-${_day(i)}T00:00:00Z',
      'kind': 'income',
      'category': 'fees',
      'amount': 100.0,
      'status': 'posted',
    };

Map<String, dynamic> _accountRow(int i) => {
      'id': 'acc-$i',
      'tenant_id': _tenant,
      'code': 'ACC-${i.toString().padLeft(4, '0')}',
      'name': 'Account $i',
      'account_type': 'asset',
      'is_active': true,
      'opening_balance': 0,
    };

Map<String, dynamic> _incomeRow(int i) => {
      'id': 'inc-$i',
      'tenant_id': _tenant,
      'source_type': 'donation',
      'amount': 100.0,
      'received_date': '2026-01-${_day(i)}',
      'status': 'posted',
    };

Map<String, dynamic> _expenseRow(int i) => {
      'id': 'exp-$i',
      'tenant_id': _tenant,
      'category': 'utility',
      'amount': 50.0,
      'expense_date': '2026-01-${_day(i)}',
      'status': 'posted',
    };

Map<String, dynamic> _allocationRow(int i) => {
      'id': 'alloc-$i',
      'tenant_id': _tenant,
      'payment_id': 'pay-1',
      'invoice_id': 'inv-1',
      'amount': 10.0,
    };

Map<String, dynamic> _feeStructureRow(int i) => {
      'id': 'fs-$i',
      'tenant_id': _tenant,
      'name': 'Structure $i',
      'academic_year': '2026',
      'is_active': true,
    };

Map<String, dynamic> _feeItemRow(int i, {required String structureId}) => {
      'id': 'item-$structureId-$i',
      'tenant_id': _tenant,
      'fee_structure_id': structureId,
      'name': 'Item $i',
      'amount': 100.0,
      'frequency': 'monthly',
      'is_active': true,
    };
