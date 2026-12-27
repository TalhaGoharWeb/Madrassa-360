/// Wave G scale regressions (deep audit 2026-12-14, Area 3).
///
/// NEW-H1: fee_status_by_student / outstanding_fee_ids /
/// fee_paid_totals_by_student returned TABLE(...), so PostgREST's
/// 1,000-row cap silently truncated them. Migration 088 returns
/// a single JSONB {"rows":[...]} value; these tests drive the
/// REAL repository with a fake returning >1,000 students/ids in
/// the JSONB shape and prove nothing is truncated, plus the
/// legacy TABLE shape still parses (client ships before 088).
///
/// Also: fee register is a bounded newest window with server
/// search (not full history), outstanding dues are a bounded
/// oldest window with honest hasMore, paid totals chunk past
/// 1,000 ids, fetchAllPages fetches large lists in parallel
/// batches without losing order/completeness, and the dues tab
/// batches paid totals into ONE aggregate watch.
library;

import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/utils/paged_query.dart';
import 'package:madrasa_360/data/local/app_database.dart';
import 'package:madrasa_360/data/models/fee.dart';
import 'package:madrasa_360/data/repositories/fee_repository.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _tenant = 't1';

AppDatabase _openDb() {
  final db = AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  return db;
}

Map<String, dynamic> _feeRow(
  int i, {
  String? id,
  String studentId = 'stu-1',
  String name = 'Student',
  String dueDate = '2026-01-15',
  double due = 1000,
  double paid = 0,
}) =>
    {
      'id': id ?? 'fee-$i',
      'tenant_id': _tenant,
      'student_id': studentId,
      'month': '2026-01',
      'amount_due': due,
      'amount_paid': paid,
      'due_date': dueDate,
      'paid_date': null,
      'deleted_at': null,
      'students': {
        'name': name,
        'roll_no': '$i',
        'classes': {'name': 'Class A'},
      },
    };

void main() {
  group('NEW-H1 JSONB RPCs are not truncated at 1,000', () {
    test('fee_status_by_student: 2,500 students in one JSONB value', () async {
      final fake = _FakeClient()
        ..rpcResults['fee_status_by_student'] = {
          'rows': [
            for (var i = 0; i < 2500; i++)
              {'student_id': 'stu-$i', 'status': i.isEven ? 'paid' : 'partial'},
          ],
        };
      final repo = LocalFeeRepository(_openDb(), null, client: fake);
      final map = await repo.getFeeStatusByStudent(tenantId: _tenant);
      expect(map, hasLength(2500));
      expect(map['stu-2499'], FeeStatus.partial);
      expect(map['stu-2498'], FeeStatus.paid);
    });

    test('fee_status_by_student: legacy TABLE list still parses', () async {
      final fake = _FakeClient()
        ..rpcResults['fee_status_by_student'] = [
          {'student_id': 'a', 'status': 'past_due'},
          {'student_id': 'b', 'status': 'pending'},
        ];
      final repo = LocalFeeRepository(_openDb(), null, client: fake);
      final map = await repo.getFeeStatusByStudent(tenantId: _tenant);
      expect(map, {'a': FeeStatus.pastDue, 'b': FeeStatus.pending});
    });

    test('outstanding_fee_ids: 2,500 ids, window honours hasMore', () async {
      final fake = _FakeClient();
      fake.tables['fees'] = [
        for (var i = 0; i < 2500; i++)
          _feeRow(
            i,
            id: 'fee-${i.toString().padLeft(4, '0')}',
            dueDate:
                '2026-${(i ~/ 28 % 12 + 1).toString().padLeft(2, '0')}-${(i % 28 + 1).toString().padLeft(2, '0')}',
          ),
      ];
      fake.rpcResults['outstanding_fee_ids'] = {
        'rows': [
          for (var i = 0; i < 2500; i++)
            {'fee_id': 'fee-${i.toString().padLeft(4, '0')}'},
        ],
      };
      final repo = LocalFeeRepository(_openDb(), null, client: fake);

      // Default window: oldest 500, honestly flagged.
      final window = await repo.getOutstandingFeesWindow(tenantId: _tenant);
      expect(window.items, hasLength(outstandingFeesLimit));
      expect(window.hasMore, isTrue);

      // A caller asking for all of them gets all 2,500 — the RPC
      // response itself was never capped at 1,000.
      final all = await repo.getOutstandingFeesWindow(
        tenantId: _tenant,
        limit: 3000,
      );
      expect(all.items, hasLength(2500));
      expect(all.hasMore, isFalse);
      expect(all.items.map((f) => f.id).toSet(), hasLength(2500));
    });

    test('fee_paid_totals_by_student: 2,500 ids chunk, none lost', () async {
      final fake = _FakeClient();
      fake.rpcHandler = (name, params) {
        final ids = (params['p_student_ids'] as List).cast<String>();
        return {
          'rows': [
            for (final id in ids) {'student_id': id, 'total_paid': 42.0},
          ],
        };
      };
      final repo = LocalFeeRepository(_openDb(), null, client: fake);
      final ids = [for (var i = 0; i < 2500; i++) 'stu-$i'];
      final totals = await repo.getPaidTotalsByStudent(ids, tenantId: _tenant);
      expect(totals, hasLength(2500));
      expect(totals['stu-2499'], 42.0);
      // 1,000-id chunks: 3 calls, each under the server cap.
      expect(fake.rpcCalls['fee_paid_totals_by_student'], 3);
    });
  });

  group('fee register window + server search', () {
    test('newest 500 of 1,200, hasMore honest', () async {
      final fake = _FakeClient();
      fake.tables['fees'] = [
        for (var i = 0; i < 1200; i++)
          _feeRow(
            i,
            dueDate:
                '${2020 + i ~/ 336}-${(i ~/ 28 % 12 + 1).toString().padLeft(2, '0')}-${(i % 28 + 1).toString().padLeft(2, '0')}',
          ),
      ];
      final repo = LocalFeeRepository(_openDb(), null, client: fake);
      final window = await repo.getFeeRegister(tenantId: _tenant);
      expect(window.items, hasLength(feeRegisterLimit));
      expect(window.hasMore, isTrue);
      // Newest first.
      final dates = window.items.map((f) => f.dueDate).toList();
      expect(dates, [...dates]..sort((a, b) => b.compareTo(a)));
    });

    test('search finds an OLD row by student name, server-side', () async {
      final fake = _FakeClient();
      fake.tables['students'] = [
        {
          'id': 'stu-old',
          'tenant_id': _tenant,
          'name': 'پرانا طالب علم',
          'roll_no': '7',
          'class_id': 'c1',
          'deleted_at': null,
        },
        {
          'id': 'stu-new',
          'tenant_id': _tenant,
          'name': 'نیا طالب علم',
          'roll_no': '8',
          'class_id': 'c1',
          'deleted_at': null,
        },
      ];
      fake.tables['classes'] = [
        {'id': 'c1', 'tenant_id': _tenant, 'name': 'Class A'},
      ];
      fake.tables['fees'] = [
        _feeRow(
          1,
          id: 'fee-old',
          studentId: 'stu-old',
          name: 'پرانا طالب علم',
          dueDate: '2020-01-15',
        ),
        for (var i = 0; i < 600; i++)
          _feeRow(
            100 + i,
            studentId: 'stu-new',
            name: 'نیا طالب علم',
            dueDate: '2026-01-15',
          ),
      ];
      final repo = LocalFeeRepository(_openDb(), null, client: fake);
      // The old row is far outside the newest-500 window…
      final window = await repo.getFeeRegister(tenantId: _tenant);
      expect(window.items.any((f) => f.id == 'fee-old'), isFalse);
      // …but server search finds it.
      final found = await repo.getFeeRegister(
        tenantId: _tenant,
        query: 'پرانا',
      );
      expect(found.items.map((f) => f.id), ['fee-old']);
      expect(found.hasMore, isFalse);
    });
  });

  group('fetchAllPages parallel batches', () {
    test('large list: parallel, ordered, complete', () async {
      var inFlight = 0;
      var maxInFlight = 0;
      Future<List<dynamic>> page(int from, int to) async {
        inFlight++;
        maxInFlight = inFlight > maxInFlight ? inFlight : maxInFlight;
        await Future<void>.delayed(const Duration(milliseconds: 5));
        inFlight--;
        return [
          for (var i = from; i <= to && i < 2501; i++) {'n': i},
        ];
      }

      final rows = await fetchAllPages<int>(page, (r) => r['n'] as int);
      expect(rows, [for (var i = 0; i < 2501; i++) i]);
      expect(
        maxInFlight,
        greaterThan(1),
        reason: 'pages after the first must overlap',
      );
      expect(maxInFlight, lessThanOrEqualTo(pagedQueryParallelism));
    });

    test('small list keeps single-request behaviour', () async {
      var calls = 0;
      final rows = await fetchAllPages<int>((from, to) async {
        calls++;
        return [
          {'n': 1},
        ];
      }, (r) => r['n'] as int);
      expect(rows, [1]);
      expect(calls, 1);
    });

    test('error past the true end is ignored; before it, throws', () async {
      // 600 rows: page 1 full (500), batch pages at 500 (100,
      // short = end), 1000/1500/2000 speculative. Error at 1500
      // is past the end and must not fail the read.
      Future<List<dynamic>> page(int from, int to) async {
        if (from == 1500) throw StateError('speculative boom');
        return [
          for (var i = from; i <= to && i < 600; i++) {'n': i},
        ];
      }

      final rows = await fetchAllPages<int>(page, (r) => r['n'] as int);
      expect(rows, hasLength(600));

      // Error on a page that holds real rows still fails.
      Future<List<dynamic>> badPage(int from, int to) async {
        if (from == 500) throw StateError('real boom');
        return [
          for (var i = from; i <= to && i < 1600; i++) {'n': i},
        ];
      }

      await expectLater(
        fetchAllPages<int>(badPage, (r) => r['n'] as int),
        throwsStateError,
      );
    });
  });

  group('migration 088 shape + dues batching (static)', () {
    // Strip -- comments so header prose cannot satisfy (or
    // break) a marker — same rule as the redefinition guard.
    final sql = File('supabase/migrations/088_wave_g_scale.sql')
        .readAsStringSync()
        .replaceAll(RegExp(r'--[^\n]*'), '');

    test('all three RPCs return JSONB, none returns TABLE', () {
      expect('RETURNS JSONB'.allMatches(sql), hasLength(3));
      expect(sql.contains('RETURNS TABLE'), isFalse);
      expect(sql.contains("'088_wave_g_scale'"), isTrue);
    });

    test('security posture preserved per function', () {
      // fee_status stays INVOKER (082); the two 085 aggregates
      // stay DEFINER with auth + permission + guardian checks.
      expect('SECURITY INVOKER'.allMatches(sql), hasLength(1));
      expect('SECURITY DEFINER'.allMatches(sql), hasLength(2));
      expect(sql.contains('parent_user_id = auth.uid()'), isTrue);
      expect(sql.contains("'fees.view'"), isTrue);
      expect(sql.contains("'fees.collect'"), isTrue);
      expect('SET search_path = public'.allMatches(sql), hasLength(3));
      // DROP removes the ACL: every function re-revokes
      // PUBLIC/anon and re-grants authenticated in this file.
      for (final fn in [
        'fee_status_by_student(UUID)',
        'fee_paid_totals_by_student(UUID, UUID[])',
        'outstanding_fee_ids(UUID)',
      ]) {
        expect(sql.contains('REVOKE ALL ON FUNCTION'), isTrue);
        expect(
          RegExp(
            'REVOKE ALL ON FUNCTION\\s+(?:public\\.)?${RegExp.escape(fn.split('(').first)}',
          ).hasMatch(sql.replaceAll('\n', ' ')),
          isTrue,
          reason: '$fn revoke',
        );
      }
      expect('FROM anon;'.allMatches(sql), hasLength(3));
      expect('TO authenticated, service_role;'.allMatches(sql), hasLength(3));
    });

    test('dues tab watches paid totals exactly once (batched)', () {
      final src = File('lib/presentation/screens/finance/finance_dues_tab.dart')
          .readAsStringSync();
      expect('feePaidTotalsProvider('.allMatches(src), hasLength(1));
    });
  });
}

// ── Fake PostgREST + RPC client ────────────────────────────────

class _FakeClient extends SupabaseClient {
  _FakeClient() : super('http://localhost:54321', 'test-key');

  final Map<String, List<Map<String, dynamic>>> tables = {};
  final Map<String, Object?> rpcResults = {};
  final Map<String, int> rpcCalls = {};
  Object? Function(String name, Map<String, dynamic> params)? rpcHandler;

  @override
  SupabaseQueryBuilder from(String table) => _FakeQuery(this, table);

  @override
  PostgrestFilterBuilder<T> rpc<T>(
    String fn, {
    Map<String, dynamic>? params,
    dynamic get = false,
  }) {
    rpcCalls[fn] = (rpcCalls[fn] ?? 0) + 1;
    final result = rpcHandler?.call(fn, params ?? {}) ?? rpcResults[fn];
    return _FakeRpc<T>(result);
  }
}

class _FakeRpc<T> extends PostgrestFilterBuilder<T> {
  _FakeRpc(this._result)
      : super(
          PostgrestBuilder<T, T, T>(
            url: Uri.parse('http://localhost:54321/rest/v1/rpc/x'),
            headers: const {},
          ),
        );

  final Object? _result;

  @override
  Future<U> then<U>(
    FutureOr<U> Function(T value) onValue, {
    Function? onError,
  }) =>
      Future<T>.value(_result as T).then(onValue, onError: onError);
}

class _FakeQuery extends SupabaseQueryBuilder {
  _FakeQuery(this._client, this._table)
      : super(
          'http://localhost:54321/rest/v1/$_table',
          RealtimeClient('ws://localhost:54321/realtime/v1'),
          schema: 'public',
          table: _table,
          incrementId: 1,
          isolate: null,
        );

  final _FakeClient _client;
  final String _table;

  @override
  PostgrestFilterBuilder<PostgrestList> select([String columns = '*']) =>
      _FakeFilter(_client, _table);
}

// ignore: must_be_immutable
class _FakeFilter extends PostgrestFilterBuilder<PostgrestList> {
  _FakeFilter(this._client, this._table)
      : super(
          PostgrestBuilder<PostgrestList, PostgrestList, PostgrestList>(
            url: Uri.parse('http://localhost:54321/rest/v1/$_table'),
            headers: const {},
          ),
        );

  final _FakeClient _client;
  final String _table;
  final Map<String, Object> _eq = {};
  final Set<String> _isNull = {};
  final Map<String, List<Object?>> _in = {};
  final Map<String, String> _ilike = {};
  final List<({String column, bool ascending})> _orders = [];
  int? _from;
  int? _to;

  @override
  PostgrestFilterBuilder<PostgrestList> eq(String column, Object value) {
    _eq[column] = value;
    return this;
  }

  @override
  PostgrestFilterBuilder<PostgrestList> isFilter(String column, bool? value) {
    if (value == null) _isNull.add(column);
    return this;
  }

  @override
  PostgrestFilterBuilder<PostgrestList> inFilter(
    String column,
    List<Object?> values,
  ) {
    _in[column] = values;
    return this;
  }

  @override
  PostgrestFilterBuilder<PostgrestList> ilike(String column, String pattern) {
    _ilike[column] = pattern;
    return this;
  }

  @override
  PostgrestTransformBuilder<PostgrestList> order(
    String column, {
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
    _from = from;
    _to = to;
    return this;
  }

  @override
  Future<U> then<U>(
    FutureOr<U> Function(PostgrestList value) onValue, {
    Function? onError,
  }) =>
      Future<PostgrestList>.value(_run()).then(onValue, onError: onError);

  PostgrestList _run() {
    var out = (_client.tables[_table] ?? const <Map<String, dynamic>>[]).where((
      row,
    ) {
      for (final e in _eq.entries) {
        if (row[e.key] != e.value) return false;
      }
      for (final c in _isNull) {
        if (row[c] != null) return false;
      }
      for (final e in _in.entries) {
        if (!e.value.contains(row[e.key])) return false;
      }
      for (final e in _ilike.entries) {
        final needle =
            e.value.replaceAll('%', '').replaceAll(r'\%', '%').toLowerCase();
        if (!'${row[e.key] ?? ''}'.toLowerCase().contains(needle)) {
          return false;
        }
      }
      return true;
    }).toList();
    for (final o in _orders.reversed) {
      out.sort((a, b) {
        final cmp = '${a[o.column]}'.compareTo('${b[o.column]}');
        return o.ascending ? cmp : -cmp;
      });
    }
    if (_from != null && _to != null) {
      if (_from! >= out.length) return <Map<String, dynamic>>[];
      final to = _to!.clamp(_from!, out.length - 1);
      return out.sublist(_from!, to + 1);
    }
    return out.take(1000).toList();
  }
}
