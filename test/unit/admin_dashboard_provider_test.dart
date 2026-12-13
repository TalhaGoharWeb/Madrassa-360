/// Admin dashboard "اس ماہ وصولی" (REG-P3-039) + paged fee read
/// (REG-P2-041).
///
/// The old dashboard summed fee-row `amount_paid` where
/// `month == monthKey` — the exact heuristic Wave 3 removed from the
/// finance hub (REG-P2-025). The dashboard now computes the month
/// collection from POSTED `payments` rows only
/// ([aggregateDashboardFeeTotals]), and both list reads page past
/// PostgREST's 1,000-row silent truncation with `.range()`.
///
/// The fake below is a test double in the repo's established style
/// (cf. `_FakePagedSupabaseClient` in
/// `fee_finance_pagination_test.dart`): it implements the REAL
/// PostgREST contract against in-memory tables — a response WITHOUT
/// a `Range` is capped at 1,000 rows, WITH a `Range` it returns
/// exactly that inclusive slice — plus the `gte` / `lt` / `limit`
/// the dashboard queries use. The REAL `dashboardStatsProvider`
/// code path is exercised, including its `.range()` paging loops,
/// without a live database.

import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/sync/sync_providers.dart';
import 'package:madrasa_360/data/local/app_database.dart';
import 'package:madrasa_360/providers/admin_dashboard_provider.dart';
import 'package:madrasa_360/providers/fee_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _tenant = 't1';

String _ymd(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

void main() {
  group('aggregateDashboardFeeTotals (REG-P3-039)', () {
    const monthKey = '2026-09';

    /// A fee row paid in September: under the OLD heuristic its
    /// `amount_paid` counted towards the month. It must not now.
    Map<String, dynamic> septPaidFee() => {
          'amount_due': 5000.0,
          'amount_paid': 5000.0,
          'status': 'paid',
          'month': '2026-09',
          'paid_date': '2026-09-15',
          'updated_at': '2026-09-15T00:00:00Z',
          'students': {'name': 'Ahmed'},
        };

    test('September paidDate fee row + zero payments -> 0', () {
      final totals = aggregateDashboardFeeTotals(
        feeRows: [septPaidFee()],
        paymentRows: const [],
        monthKey: monthKey,
      );
      expect(totals.monthCollected, 0);
      // The fee row still feeds the target + the activity feed.
      expect(totals.monthTarget, 5000);
      expect(totals.paidFees, hasLength(1));
    });

    test('a posted payment in-month counts once; the fee row adds nothing', () {
      final totals = aggregateDashboardFeeTotals(
        feeRows: [septPaidFee()],
        paymentRows: const [
          {'status': 'posted', 'payment_date': '2026-09-10', 'amount': 2500.0},
        ],
        monthKey: monthKey,
      );
      // Not 5000 (fee) + 2500 (payment): the payment counts once.
      expect(totals.monthCollected, 2500);
    });

    test('draft payments and other-month posted payments count nothing', () {
      final totals = aggregateDashboardFeeTotals(
        feeRows: [septPaidFee()],
        paymentRows: const [
          {'status': 'draft', 'payment_date': '2026-09-10', 'amount': 9999.0},
          {'status': 'posted', 'payment_date': '2026-08-31', 'amount': 7777.0},
          {'status': 'posted', 'payment_date': '2026-10-01', 'amount': 5555.0},
        ],
        monthKey: monthKey,
      );
      expect(totals.monthCollected, 0);
    });

    test('pending balances still come from fee rows', () {
      final totals = aggregateDashboardFeeTotals(
        feeRows: [
          {
            'amount_due': 1000.0,
            'amount_paid': 400.0,
            'status': 'partial',
            'month': '2026-09',
            'paid_date': null,
            'updated_at': '2026-09-01T00:00:00Z',
          },
          {
            'amount_due': 2000.0,
            'amount_paid': 0.0,
            'status': 'pending',
            'month': '2026-10',
            'paid_date': null,
            'updated_at': '2026-09-01T00:00:00Z',
          },
        ],
        paymentRows: const [],
        monthKey: monthKey,
      );
      expect(totals.pending, 600 + 2000);
      // Only this month's dues count towards the target.
      expect(totals.monthTarget, 1000);
      expect(totals.monthCollected, 0);
    });
  });

  group('dashboardStatsProvider (REG-P3-039 + REG-P2-041)', () {
    test('1,050 fee rows page in full; collection is payments-only', () async {
      final now = DateTime.now();
      final monthKey = '${now.year}-${now.month.toString().padLeft(2, '0')}';
      final today = _ymd(now);
      final lastMonth = DateTime(now.year, now.month - 1, 15);

      final fake = _FakeDashboardSupabaseClient();
      // 1,500 active students: an ID-list headcount would cap at
      // 1,000; the exact head-count must report all of them.
      fake.tables['students'] = [
        for (var i = 0; i < 1500; i++)
          {
            'id': 'stu-$i',
            'tenant_id': _tenant,
            'is_active': true,
            'name': 'Student $i',
            'created_at': '${today}T00:00:00Z',
            'deleted_at': null,
          },
      ];
      fake.tables['staff'] = [
        {
          'id': 'st-1',
          'tenant_id': _tenant,
          'is_active': true,
          'department': 'تعلیمی'
        },
      ];
      fake.tables['darjas'] = [
        {'id': 'd1', 'tenant_id': _tenant},
        {'id': 'd2', 'tenant_id': _tenant},
      ];
      fake.tables['attendance'] = [
        {
          'student_id': 'stu-1',
          'status': 'present',
          'tenant_id': _tenant,
          'date': today,
          'deleted_at': null,
        },
        // Same student, second timing: must not double-count.
        {
          'student_id': 'stu-1',
          'status': 'absent',
          'tenant_id': _tenant,
          'date': today,
          'deleted_at': null,
        },
        {
          'student_id': 'stu-2',
          'status': 'absent',
          'tenant_id': _tenant,
          'date': today,
          'deleted_at': null,
        },
      ];
      // 1,050 pending fee rows — past the 1,000-row cap, so a
      // range-less read would silently drop 50 of them.
      fake.tables['fees'] = [
        for (var i = 0; i < 1050; i++)
          {
            'amount_due': 1000.0,
            'amount_paid': 0.0,
            'status': 'pending',
            'month': monthKey,
            'paid_date': null,
            'updated_at': '2026-01-01T00:00:00Z',
            'tenant_id': _tenant,
            'students': {'name': 'Student $i'},
          },
        // A paid fee row in-month: must NOT inflate the collection.
        {
          'amount_due': 5000.0,
          'amount_paid': 5000.0,
          'status': 'paid',
          'month': monthKey,
          'paid_date': today,
          'updated_at': '${today}T00:00:00Z',
          'tenant_id': _tenant,
          'students': {'name': 'Ahmed'},
        },
      ];
      fake.tables['payments'] = [
        {
          'amount': 2500.0,
          'payment_date': today,
          'status': 'posted',
          'tenant_id': _tenant,
        },
        {
          'amount': 9999.0,
          'payment_date': today,
          'status': 'draft',
          'tenant_id': _tenant,
        },
        {
          'amount': 7777.0,
          'payment_date': _ymd(lastMonth),
          'status': 'posted',
          'tenant_id': _tenant,
        },
      ];

      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = ProviderContainer(overrides: [
        currentTenantIdProvider.overrideWithValue(_tenant),
        dashboardSupabaseClientProvider.overrideWithValue(fake),
        feeSupabaseClientProvider.overrideWithValue(fake),
        appDatabaseProvider.overrideWithValue(db),
        syncEngineProvider.overrideWithValue(null),
      ]);
      addTearDown(container.dispose);

      final stats = await container.read(dashboardStatsProvider.future);

      expect(stats.totalStudents, 1500);
      expect(stats.totalTeachers, 1);
      expect(stats.totalClasses, 2);
      expect(stats.todayPresent, 1);
      expect(stats.todayAbsent, 1);
      // All 1,050 pending rows counted (range-less would give 1,000).
      expect(stats.pendingFees, 1050 * 1000);
      expect(stats.monthlyTarget, 1050 * 1000 + 5000);
      // Only the one posted in-month payment — not the 5,000 paid
      // fee row, not the draft, not last month's payment.
      expect(stats.collectedThisMonth, 2500);
      // PERF-C1: NO fee/payment history is downloaded at all — the
      // totals came from the dashboard_fee_totals RPC, counts from
      // exact head-counts (limit 0).
      expect(fake.rangesRequested['fees'], isNull);
      expect(fake.rangesRequested['payments'], isNull);
      expect(fake.rpcCalls, contains('dashboard_fee_totals'));
      expect(fake.rpcCalls, contains('dashboard_attendance_today'));
      expect(fake.countRequests, greaterThanOrEqualTo(4));
      expect(stats.pendingFeeCount, 1050);
    });

    test(
        'one failing query marks only its section unavailable — '
        'never a false zero board (phase 14c)', () async {
      final fake = _FakeDashboardSupabaseClient();
      fake.tables['students'] = [
        for (var i = 0; i < 28; i++)
          {
            'id': 'stu-$i',
            'tenant_id': _tenant,
            'is_active': true,
            'name': 'Student $i',
            'created_at': '2026-01-01T00:00:00Z',
          },
      ];
      fake.tables['staff'] = [
        {
          'id': 'st-1',
          'tenant_id': _tenant,
          'is_active': true,
          'department': 'تعلیمی'
        },
      ];
      fake.tables['darjas'] = [
        {'id': 'd1', 'tenant_id': _tenant}
      ];
      fake.tables['attendance'] = [];
      fake.tables['fees'] = [];
      fake.tables['payments'] = [];
      // The paged fees read dies (slow 3G / timeout in the field).
      fake.failingTables.add('fees');

      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = ProviderContainer(overrides: [
        currentTenantIdProvider.overrideWithValue(_tenant),
        dashboardSupabaseClientProvider.overrideWithValue(fake),
        feeSupabaseClientProvider.overrideWithValue(fake),
        appDatabaseProvider.overrideWithValue(db),
        syncEngineProvider.overrideWithValue(null),
      ]);
      addTearDown(container.dispose);

      final stats = await container.read(dashboardStatsProvider.future);
      // Counts stay truthful; only the fee section is unavailable.
      expect(stats.totalStudents, 28);
      expect(stats.totalTeachers, 1);
      expect(stats.countsUnavailable, isFalse);
      expect(stats.feesUnavailable, isTrue);
    });

    test('students query failure -> countsUnavailable, fees still real',
        () async {
      final now = DateTime.now();
      final monthKey = '${now.year}-${now.month.toString().padLeft(2, '0')}';
      final fake = _FakeDashboardSupabaseClient();
      fake.tables['staff'] = [];
      fake.tables['darjas'] = [];
      fake.tables['attendance'] = [];
      fake.tables['fees'] = [
        {
          'amount_due': 4050.0,
          'amount_paid': 0.0,
          'status': 'pending',
          'month': monthKey,
          'paid_date': null,
          'updated_at': '2026-01-01T00:00:00Z',
          'tenant_id': _tenant,
          'students': {'name': 'Ahmed'},
        },
      ];
      fake.tables['payments'] = [];
      fake.failingTables.add('students');

      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = ProviderContainer(overrides: [
        currentTenantIdProvider.overrideWithValue(_tenant),
        dashboardSupabaseClientProvider.overrideWithValue(fake),
        feeSupabaseClientProvider.overrideWithValue(fake),
        appDatabaseProvider.overrideWithValue(db),
        syncEngineProvider.overrideWithValue(null),
      ]);
      addTearDown(container.dispose);

      final stats = await container.read(dashboardStatsProvider.future);
      expect(stats.countsUnavailable, isTrue);
      expect(stats.feesUnavailable, isFalse);
      expect(stats.pendingFees, 4050);
    });
  });
}

// ─────────────────────────────────────────────
// Fake PostgREST server (REG-P2-041 test double)
// ─────────────────────────────────────────────

/// In-memory tables + the real PostgREST response contract: a read with
/// no `Range` is capped at 1,000 rows; a read with a `Range` returns
/// exactly that inclusive slice (after `eq`/`gte`/`lt` filters,
/// `order` and `limit`).
class _FakeDashboardSupabaseClient extends SupabaseClient {
  _FakeDashboardSupabaseClient() : super('http://localhost:54321', 'test-key');

  /// table -> rows, in server shape.
  final Map<String, List<Map<String, dynamic>>> tables = {};

  /// Every (from, to) range requested, per table, in call order.
  final Map<String, List<(int, int)>> rangesRequested = {};

  /// Tables whose reads throw (phase 14c per-query isolation).
  final Set<String> failingTables = {};

  final List<String> rpcCalls = [];
  int countRequests = 0;

  @override
  SupabaseQueryBuilder from(String table) => _FakeDashboardQuery(this, table);

  /// Miniature of migration 082's aggregates over the in-memory
  /// tables, with the same money semantics: dues from fee rows,
  /// collected only from POSTED payments.
  @override
  PostgrestFilterBuilder<T> rpc<T>(String fn,
      {Map<String, dynamic>? params, get = false}) {
    rpcCalls.add(fn);
    return _FakeRpc<T>(() {
      if (fn == 'dashboard_fee_totals') {
        if (failingTables.contains('fees')) {
          throw Exception('simulated failure: fees rpc');
        }
        final month = params?['p_month'] as String?;
        final monthStart = params?['p_month_start'] as String?;
        final nextMonth = params?['p_next_month_start'] as String?;
        final fees = (tables['fees'] ?? const [])
            .where((r) => r['tenant_id'] == params?['p_tenant_id'])
            .toList();
        double remaining(Map<String, dynamic> r) =>
            (r['amount_due'] as num).toDouble() -
            (r['amount_paid'] as num).toDouble();
        final pendingRows = fees
            .where(
                (r) => ['pending', 'past_due', 'partial'].contains(r['status']))
            .toList();
        final payments = (tables['payments'] ?? const [])
            .where((r) =>
                r['tenant_id'] == params?['p_tenant_id'] &&
                r['status'] == 'posted')
            .toList();
        return <String, dynamic>{
          'pending': pendingRows.fold<double>(0, (s, r) => s + remaining(r)),
          'pending_count': pendingRows.length,
          'month_target': fees.where((r) => r['month'] == month).fold<double>(
              0, (s, r) => s + (r['amount_due'] as num).toDouble()),
          'month_collected': payments
              .where((r) =>
                  '${r['payment_date']}'.compareTo(monthStart ?? '') >= 0 &&
                  '${r['payment_date']}'.compareTo(nextMonth ?? '') < 0)
              .fold<double>(0, (s, r) => s + (r['amount'] as num).toDouble()),
          'today_collected': 0,
          'outstanding': 0,
          'outstanding_records': 0,
          'overdue_records': 0,
          'summary_students': 0,
          'summary_paid_count': 0,
          'summary_pending_count': 0,
          'summary_total_collected': 0,
          'summary_total_due': 0,
          'top_pending': const [],
          'recent_paid': const [],
        } as T;
      }
      if (fn == 'dashboard_attendance_today') {
        final rows = (tables['attendance'] ?? const [])
            .where((r) =>
                r['tenant_id'] == params?['p_tenant_id'] &&
                r['date'] == params?['p_date'])
            .toList();
        final byStudent = <String, Set<String>>{};
        for (final r in rows) {
          (byStudent['${r['student_id']}'] ??= {}).add('${r['status']}');
        }
        var present = 0, absent = 0, leave = 0;
        for (final s in byStudent.values) {
          if (s.contains('present') || s.contains('late')) {
            present++;
          } else if (s.contains('absent')) {
            absent++;
          } else {
            leave++;
          }
        }
        return <String, dynamic>{
          'present': present,
          'absent': absent,
          'leave': leave,
        } as T;
      }
      throw Exception('unknown rpc $fn');
    });
  }
}

class _FakeDashboardQuery extends SupabaseQueryBuilder {
  _FakeDashboardQuery(this._client, this._table)
      : super(
          'http://localhost:54321/rest/v1/$_table',
          RealtimeClient('ws://localhost:54321/realtime/v1'),
          schema: 'public',
          table: _table,
          incrementId: 1,
          isolate: null,
        );

  final _FakeDashboardSupabaseClient _client;
  final String _table;

  @override
  PostgrestFilterBuilder<PostgrestList> select([String columns = '*']) =>
      _FakeDashboardFilter(_client, _table);
}

/// Records the `eq`/`gte`/`lt` filters, `order` keys, `limit` and
/// `range`, then answers from the fake's in-memory store — never from
/// the network. A test double: eq/order/range record state on purpose,
/// like the real builder records query params.
// ignore: must_be_immutable
class _FakeDashboardFilter extends PostgrestFilterBuilder<PostgrestList> {
  _FakeDashboardFilter(this._client, this._table)
      : super(PostgrestBuilder<PostgrestList, PostgrestList, PostgrestList>(
          url: Uri.parse('http://localhost:54321/rest/v1/$_table'),
          headers: const {},
        ));

  final _FakeDashboardSupabaseClient _client;
  final String _table;
  final Map<String, Object> _filters = {};
  final Set<String> _isNull = {};
  final Map<String, Object> _gte = {};
  final Map<String, Object> _lt = {};
  final List<({String column, bool ascending})> _orders = [];
  int? _limit;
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
  PostgrestFilterBuilder<PostgrestList> gte(String column, Object value) {
    _gte[column] = value;
    return this;
  }

  @override
  PostgrestFilterBuilder<PostgrestList> lt(String column, Object value) {
    _lt[column] = value;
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
  PostgrestTransformBuilder<PostgrestList> limit(
    int count, {
    String? referencedTable,
  }) {
    _limit = count;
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

  final Map<String, List<Object?>> _inFilters = {};

  @override
  PostgrestFilterBuilder<PostgrestList> inFilter(
      String column, List<Object?> values) {
    _inFilters[column] = values;
    return this;
  }

  @override
  ResponsePostgrestBuilder<PostgrestResponse<PostgrestList>, PostgrestList,
      PostgrestList> count([CountOption option = CountOption.exact]) {
    _client.countRequests++;
    return _FakeCountBuilder(() {
      if (_client.failingTables.contains(_table)) {
        throw Exception('simulated failure: $_table');
      }
      // Exact count over the filtered set, zero rows returned.
      return PostgrestResponse<PostgrestList>(
        data: const [],
        count: _filtered().length,
      );
    });
  }

  @override
  Future<U> then<U>(
    FutureOr<U> Function(PostgrestList value) onValue, {
    Function? onError,
  }) =>
      Future<PostgrestList>(() => _run()).then(onValue, onError: onError);

  List<Map<String, dynamic>> _filtered() =>
      (_client.tables[_table] ?? const <Map<String, dynamic>>[]).where((row) {
        for (final filter in _filters.entries) {
          if (row[filter.key] != filter.value) return false;
        }
        for (final column in _isNull) {
          if (row[column] != null) return false;
        }
        for (final filter in _gte.entries) {
          if ('${row[filter.key]}'.compareTo('${filter.value}') < 0) {
            return false;
          }
        }
        for (final filter in _lt.entries) {
          if ('${row[filter.key]}'.compareTo('${filter.value}') >= 0) {
            return false;
          }
        }
        for (final filter in _inFilters.entries) {
          if (!filter.value.contains(row[filter.key])) return false;
        }
        return true;
      }).toList();

  PostgrestList _run() {
    if (_client.failingTables.contains(_table)) {
      throw Exception('simulated failure: $_table');
    }
    var out = _filtered();
    // PostgREST applies order keys in call order; sorting in reverse
    // makes the first key dominate.
    for (final o in _orders.reversed) {
      out.sort((a, b) {
        final cmp = _compareValues(a[o.column], b[o.column]);
        return o.ascending ? cmp : -cmp;
      });
    }
    if (_limit != null && out.length > _limit!) {
      out = out.sublist(0, _limit);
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

/// Minimal thenable RPC builder for the fake.
class _FakeRpc<T> extends PostgrestFilterBuilder<T> {
  _FakeRpc(this._run)
      : super(PostgrestBuilder<T, T, T>(
          url: Uri.parse('http://localhost:54321/rest/v1/rpc'),
          headers: const {},
        ));
  final T Function() _run;
  @override
  Future<U> then<U>(FutureOr<U> Function(T value) onValue,
          {Function? onError}) =>
      Future<T>(() => _run()).then(onValue, onError: onError);
}

class _FakeCountBuilder extends ResponsePostgrestBuilder<
    PostgrestResponse<PostgrestList>, PostgrestList, PostgrestList> {
  _FakeCountBuilder(this._run)
      : super(PostgrestBuilder<PostgrestResponse<PostgrestList>, PostgrestList,
            PostgrestList>(
          url: Uri.parse('http://localhost:54321/rest/v1/count'),
          headers: const {},
        ));
  final PostgrestResponse<PostgrestList> Function() _run;
  @override
  Future<U> then<U>(
          FutureOr<U> Function(PostgrestResponse<PostgrestList> value) onValue,
          {Function? onError}) =>
      Future<PostgrestResponse<PostgrestList>>(() => _run())
          .then(onValue, onError: onError);
}
