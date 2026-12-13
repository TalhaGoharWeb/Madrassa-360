/// حفظ، نماز اور تربیت — یونٹ ٹیسٹ
/// Daily-records unit tests (Phase 13a): model mapping, projected
/// completion, and the repository's upsert contract against a
/// hand-written fake Supabase client with in-memory tables that
/// implements the UNIQUE(tenant_id, student_id, record_date) replace
/// semantics — a retry overwrites the same day's record, never
/// duplicates it. RLS/permission enforcement is server-side
/// (migration 067) and cannot be meaningfully mocked here.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_permissions.dart';
import 'package:madrasa_360/data/models/daily_records.dart';
import 'package:madrasa_360/data/repositories/daily_records_repository.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  group('model mapping', () {
    test('hifz record round-trips through upsert JSON', () {
      const record = HifzDailyRecord(
        tenantId: 't1',
        studentId: 's1',
        recordDate: '2026-12-12',
        track: HifzTrack.nazira,
        sabaqPara: 5,
        sabaqSurah: 2,
        sabaqFromAyah: 10,
        sabaqToAyah: 25,
        sabaqMistakes: 3,
        sabaqGrade: HifzGrade.good,
        sabqiPara: 4,
        sabqiGrade: HifzGrade.excellent,
        manzilPara: 1,
        manzilGrade: HifzGrade.fair,
        listenerName: 'استاد احمد',
      );
      final json = record.toUpsertJson();
      expect(json['track'], 'nazira');
      expect(json['sabaq_grade'], 'good');
      final back = HifzDailyRecord.fromJson(json);
      expect(back.track, HifzTrack.nazira);
      expect(back.sabaqPara, 5);
      expect(back.sabaqFromAyah, 10);
      expect(back.sabqiGrade, HifzGrade.excellent);
      expect(back.manzilGrade, HifzGrade.fair);
      expect(back.listenerName, 'استاد احمد');
    });

    test('unknown grade/track strings parse safely', () {
      final r = HifzDailyRecord.fromJson(const {
        'tenant_id': 't1',
        'student_id': 's1',
        'record_date': '2026-12-12',
        'track': 'bogus',
        'sabaq_grade': 'bogus',
      });
      expect(r.track, HifzTrack.hifz);
      expect(r.sabaqGrade, isNull);
    });

    test('namaz record maps prayer columns and counts marks', () {
      final r = NamazDailyRecord.fromJson(const {
        'tenant_id': 't1',
        'student_id': 's1',
        'record_date': '2026-12-12',
        'fajr': 'masjid',
        'dhuhr': 'home',
        'asr': 'qada',
        'maghrib': null,
        'isha': 'missed',
        'sunnah_done': true,
      });
      expect(r.statusOf(Prayer.fajr), NamazStatus.masjid);
      expect(r.statusOf(Prayer.maghrib), isNull);
      expect(r.markedCount, 4);
      final json = r.toUpsertJson();
      expect(json['fajr'], 'masjid');
      expect(json['maghrib'], isNull);
      expect(json['sunnah_done'], isTrue);
    });

    test('projected completion needs pace data, else null', () {
      final noStart = StudentHifzProgress(
        tenantId: 't1',
        studentId: 's1',
        completedParas: 10,
      );
      expect(
          noStart.projectedCompletion(today: DateTime(2026, 12, 12)), isNull);

      final noneDone = StudentHifzProgress(
        tenantId: 't1',
        studentId: 's1',
        completedParas: 0,
        startedOn: DateTime(2026, 1, 1),
      );
      expect(
          noneDone.projectedCompletion(today: DateTime(2026, 12, 12)), isNull);

      final complete = StudentHifzProgress(
        tenantId: 't1',
        studentId: 's1',
        completedParas: 30,
        startedOn: DateTime(2026, 1, 1),
      );
      expect(
          complete.projectedCompletion(today: DateTime(2026, 12, 12)), isNull);

      // 15 paras in 150 days → 10 days/para → 15 left = 150 days.
      final half = StudentHifzProgress(
        tenantId: 't1',
        studentId: 's1',
        completedParas: 15,
        startedOn: DateTime(2026, 7, 15),
      );
      final projected = half.projectedCompletion(today: DateTime(2026, 12, 12));
      expect(projected, DateTime(2026, 12, 12).add(const Duration(days: 150)));
    });
  });

  group('permission codes (067 mirror)', () {
    test('six new codes are in the catalog with Urdu labels', () {
      for (final code in [
        AppPermissions.viewHifz,
        AppPermissions.recordHifz,
        AppPermissions.viewNamaz,
        AppPermissions.recordNamaz,
        AppPermissions.viewTarbiyat,
        AppPermissions.recordTarbiyat,
      ]) {
        expect(AppPermissions.allDottedCodes, contains(code));
        expect(AppPermissions.urduLabelFor(code), isNot(code));
      }
    });

    test('ustad_hifz and nazim_hifz hold hifz codes offline', () {
      final ustad = AppPermissions.fallbackFor('ustad_hifz');
      expect(ustad,
          containsAll([AppPermissions.viewHifz, AppPermissions.recordHifz]));
      final nazim = AppPermissions.fallbackFor('nazim_hifz');
      expect(nazim,
          containsAll([AppPermissions.viewHifz, AppPermissions.recordHifz]));
      expect(nazim, contains(AppPermissions.viewStudents));
    });

    test('owner/admin/mohtamim hold all six via allTenantCodes', () {
      for (final role in ['tenant_owner', 'tenant_admin', 'mohtamim']) {
        final p = AppPermissions.fallbackFor(role);
        expect(
          p,
          containsAll([
            AppPermissions.viewHifz,
            AppPermissions.recordHifz,
            AppPermissions.viewNamaz,
            AppPermissions.recordNamaz,
            AppPermissions.viewTarbiyat,
            AppPermissions.recordTarbiyat,
          ]),
          reason: role,
        );
      }
    });

    test('parent/student hold none of the six', () {
      for (final role in ['parent', 'student']) {
        final p = AppPermissions.fallbackFor(role);
        expect(p, isNot(contains(AppPermissions.viewHifz)), reason: role);
        expect(p, isNot(contains(AppPermissions.recordNamaz)), reason: role);
      }
    });
  });

  group('repository upsert contract (fake client)', () {
    late _FakeDailyClient client;
    late DailyRecordsRepository repo;

    setUp(() {
      client = _FakeDailyClient();
      repo = DailyRecordsRepository(client: client);
    });

    test('saving the same student+day twice overwrites, never duplicates',
        () async {
      HifzDailyRecord rec(int para) => HifzDailyRecord(
            tenantId: 't1',
            studentId: 's1',
            recordDate: '2026-12-12',
            sabaqPara: para,
          );
      await repo.saveHifzRecord(rec(5));
      await repo.saveHifzRecord(rec(6));

      final rows = client.tables['hifz_daily_records']!;
      expect(rows, hasLength(1));
      expect(rows.single['sabaq_para'], 6);
      expect(client.lastOnConflict, 'tenant_id,student_id,record_date');
    });

    test('namaz bulk save upserts every student once', () async {
      NamazDailyRecord rec(String sid, NamazStatus fajr) => NamazDailyRecord(
            tenantId: 't1',
            studentId: sid,
            recordDate: '2026-12-12',
            prayers: {Prayer.fajr: fajr},
          );
      await repo.saveNamazRecords(
          [rec('s1', NamazStatus.masjid), rec('s2', NamazStatus.home)]);
      await repo.saveNamazRecords([rec('s1', NamazStatus.qada)]);

      final rows = client.tables['namaz_daily_records']!;
      expect(rows, hasLength(2));
      expect(rows.firstWhere((r) => r['student_id'] == 's1')['fajr'], 'qada');
    });

    test('day reads are tenant+date scoped and keyed by student', () async {
      client.seed('tarbiyat_daily_records', [
        {
          'tenant_id': 't1',
          'student_id': 's1',
          'record_date': '2026-12-12',
          'akhlaq': 4,
        },
        {
          'tenant_id': 't2', // other tenant — must not leak
          'student_id': 's1',
          'record_date': '2026-12-12',
          'akhlaq': 1,
        },
        {
          'tenant_id': 't1',
          'student_id': 's2',
          'record_date': '2026-12-11', // other day
          'akhlaq': 2,
        },
      ]);
      final day = await repo.tarbiyatRecordsForDate(
        tenantId: 't1',
        studentIds: ['s1', 's2'],
        date: DateTime(2026, 12, 12),
      );
      expect(day.keys, ['s1']);
      expect(day['s1']!.akhlaq, 4);
    });

    test('progress upsert keys on tenant+student', () async {
      await repo.saveHifzProgress(const StudentHifzProgress(
        tenantId: 't1',
        studentId: 's1',
        completedParas: 3,
        currentPara: 4,
      ));
      await repo.saveHifzProgress(const StudentHifzProgress(
        tenantId: 't1',
        studentId: 's1',
        completedParas: 4,
        currentPara: 5,
      ));
      final rows = client.tables['student_hifz_progress']!;
      expect(rows, hasLength(1));
      expect(rows.single['completed_paras'], 4);
      expect(client.lastOnConflict, 'tenant_id,student_id');

      final read = await repo.hifzProgress(tenantId: 't1', studentId: 's1');
      expect(read!.completedParas, 4);
      final missing =
          await repo.hifzProgress(tenantId: 't1', studentId: 'nobody');
      expect(missing, isNull);
    });

    test('empty student list short-circuits without querying', () async {
      final day = await repo.hifzRecordsForDate(
        tenantId: 't1',
        studentIds: const [],
        date: DateTime(2026, 12, 12),
      );
      expect(day, isEmpty);
      expect(client.queryCount, 0);
    });
  });
}

/// In-memory fake implementing the slice of PostgREST the repository
/// uses: select + eq/inFilter/order/limit, and upsert with
/// onConflict replace semantics.
class _FakeDailyClient extends SupabaseClient {
  _FakeDailyClient() : super('http://localhost:54321', 'test-key');

  final Map<String, List<Map<String, dynamic>>> tables = {};
  String? lastOnConflict;
  int queryCount = 0;

  void seed(String table, List<Map<String, dynamic>> rows) {
    tables[table] = [...rows];
  }

  @override
  SupabaseQueryBuilder from(String table) => _FakeQuery(this, table);

  void applyUpsert(String table, Object values, String? onConflict) {
    lastOnConflict = onConflict;
    final keys = (onConflict ?? '').split(',').map((k) => k.trim()).toList();
    final rows = tables.putIfAbsent(table, () => []);
    final incoming = values is List ? values : [values];
    for (final raw in incoming) {
      final row = Map<String, dynamic>.from(raw as Map);
      final idx = rows.indexWhere(
        (r) => keys.every((k) => r[k] == row[k]),
      );
      if (idx >= 0) {
        rows[idx] = row;
      } else {
        rows.add(row);
      }
    }
  }

  List<Map<String, dynamic>> runSelect(
    String table,
    Map<String, Object> eqFilters,
    Map<String, List<Object>> inFilters,
    String? orderColumn,
    bool ascending,
    int? limit,
  ) {
    queryCount++;
    var rows = [...(tables[table] ?? const <Map<String, dynamic>>[])];
    rows = rows
        .where((r) => eqFilters.entries.every((e) => r[e.key] == e.value))
        .where(
            (r) => inFilters.entries.every((e) => e.value.contains(r[e.key])))
        .toList();
    if (orderColumn != null) {
      rows.sort((a, b) {
        final cmp = '${a[orderColumn]}'.compareTo('${b[orderColumn]}');
        return ascending ? cmp : -cmp;
      });
    }
    if (limit != null && rows.length > limit) rows = rows.sublist(0, limit);
    return rows;
  }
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

  final _FakeDailyClient _client;
  final String _table;

  @override
  PostgrestFilterBuilder<PostgrestList> select([String columns = '*']) =>
      _FakeFilter(_client, _table);

  @override
  PostgrestFilterBuilder<dynamic> upsert(
    Object values, {
    String? onConflict,
    bool ignoreDuplicates = false,
    bool defaultToNull = true,
  }) {
    _client.applyUpsert(_table, values, onConflict);
    return _FakeDone();
  }
}

class _FakeDone extends PostgrestFilterBuilder<dynamic> {
  _FakeDone()
      : super(PostgrestBuilder<dynamic, dynamic, dynamic>(
          url: Uri.parse('http://localhost:54321/rest/v1/upsert'),
          headers: const {},
        ));

  @override
  Future<U> then<U>(
    FutureOr<U> Function(dynamic value) onValue, {
    Function? onError,
  }) =>
      Future<dynamic>.value(null).then(onValue, onError: onError);
}

class _FakeFilter extends PostgrestFilterBuilder<PostgrestList> {
  _FakeFilter(this._client, this._table)
      : super(PostgrestBuilder<PostgrestList, PostgrestList, PostgrestList>(
          url: Uri.parse('http://localhost:54321/rest/v1/$_table'),
          headers: const {},
        ));

  final _FakeDailyClient _client;
  final String _table;
  final Map<String, Object> _eq = {};
  final Map<String, List<Object>> _in = {};
  final _state = _FilterState();

  @override
  PostgrestFilterBuilder<PostgrestList> eq(String column, Object value) {
    _eq[column] = value;
    return this;
  }

  @override
  PostgrestFilterBuilder<PostgrestList> inFilter(
      String column, List<dynamic> values) {
    _in[column] = values.cast<Object>();
    return this;
  }

  @override
  PostgrestFilterBuilder<PostgrestList> isFilter(String column, bool? value) {
    return this; // fake rows are never soft-deleted
  }

  @override
  PostgrestTransformBuilder<PostgrestList> order(
    String column, {
    bool ascending = false,
    bool nullsFirst = false,
    String? referencedTable,
  }) {
    _state.orderColumn = column;
    _state.ascending = ascending;
    return _FakeTransform(this);
  }

  @override
  PostgrestTransformBuilder<PostgrestList> limit(int count,
      {String? referencedTable}) {
    _state.limit = count;
    return _FakeTransform(this);
  }

  List<Map<String, dynamic>> _run() {
    final rows = _client.runSelect(
        _table, _eq, _in, _state.orderColumn, _state.ascending, _state.limit);
    final from = _state.rangeFrom;
    final to = _state.rangeTo;
    if (from == null || to == null || from >= rows.length) {
      return from == null ? rows : const [];
    }
    return rows.sublist(from, to + 1 > rows.length ? rows.length : to + 1);
  }

  @override
  Future<U> then<U>(
    FutureOr<U> Function(PostgrestList value) onValue, {
    Function? onError,
  }) =>
      Future<PostgrestList>.value(_run()).then(onValue, onError: onError);
}

class _FakeTransform extends PostgrestTransformBuilder<PostgrestList> {
  _FakeTransform(this._filter)
      : super(PostgrestBuilder<PostgrestList, PostgrestList, PostgrestList>(
          url: Uri.parse('http://localhost:54321/rest/v1/transform'),
          headers: const {},
        ));

  final _FakeFilter _filter;

  @override
  PostgrestTransformBuilder<PostgrestList> limit(int count,
      {String? referencedTable}) {
    _filter._state.limit = count;
    return this;
  }

  @override
  PostgrestTransformBuilder<PostgrestList> order(
    String column, {
    bool ascending = false,
    bool nullsFirst = false,
    String? referencedTable,
  }) {
    return this;
  }

  @override
  PostgrestTransformBuilder<PostgrestList> range(int from, int to,
      {String? referencedTable}) {
    _filter._state.rangeFrom = from;
    _filter._state.rangeTo = to;
    return this;
  }

  @override
  Future<U> then<U>(
    FutureOr<U> Function(PostgrestList value) onValue, {
    Function? onError,
  }) =>
      Future<PostgrestList>.value(_filter._run())
          .then(onValue, onError: onError);
}

class _FilterState {
  String? orderColumn;
  bool ascending = true;
  int? limit;
  int? rangeFrom;
  int? rangeTo;
}
