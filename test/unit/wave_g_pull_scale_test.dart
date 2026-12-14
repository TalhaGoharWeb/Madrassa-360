// Wave G pull scale (deep audit 2026-12-14, Area 3 NEW-H2):
//
//   * Idle cycle was 18 entities × (live + tombstone) = 36
//     SEQUENTIAL requests; first-sync paid serial RTT per page and
//     converged over ~5 h at 1,000 students. Entities now fetch
//     concurrently within their dependency-rank group (bounded),
//     rank groups stay sequential (parents land before dependents),
//     and every local-DB section is serialized so Drift never sees
//     interleaved page transactions.
//   * Wave F semantics must survive exactly: split live/tombstone
//     watermarks never jump a capped pass, capped backlog re-wakes
//     promptly on progress, auth failure pauses without starting
//     new entities.

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/sync/sync_engine.dart';
import 'package:madrasa_360/data/local/app_database.dart' as adb;

class _FakeTransport implements SyncTransport {
  final Map<String, List<Map<String, dynamic>>> liveRows = {};
  final Map<String, List<Map<String, dynamic>>> tombRows = {};

  /// Simulated RTT per fetch.
  Duration delay = Duration.zero;

  /// Tables whose live fetch throws [SyncAuthException].
  final Set<String> authFailTables = {};

  int inFlight = 0;
  int maxInFlight = 0;
  int fetches = 0;

  /// 'live:<table>' / 'tomb:<table>' in fetch-start order.
  final List<String> fetchStarts = [];

  @override
  Future<Map<String, dynamic>?> applyOp(Map<String, Object?> params) async =>
      {'ok': true, 'new_revision': 1};

  List<Map<String, dynamic>> _page(
    Map<String, List<Map<String, dynamic>>> source,
    String table,
    int afterVersion,
    int limit,
  ) {
    final rows = (source[table] ?? const [])
        .where(
          (r) => ((r['server_version'] as num?)?.toInt() ?? 0) > afterVersion,
        )
        .toList()
      ..sort(
        (a, b) => ((a['server_version'] as num?)?.toInt() ?? 0).compareTo(
          (b['server_version'] as num?)?.toInt() ?? 0,
        ),
      );
    return rows.take(limit).toList();
  }

  Future<List<Map<String, dynamic>>> _fetch(
    String kind,
    Map<String, List<Map<String, dynamic>>> source,
    String table,
    int afterVersion,
    int limit,
  ) async {
    fetches++;
    fetchStarts.add('$kind:$table');
    inFlight++;
    if (inFlight > maxInFlight) maxInFlight = inFlight;
    try {
      if (delay > Duration.zero) await Future<void>.delayed(delay);
      if (kind == 'live' && authFailTables.contains(table)) {
        throw const SyncAuthException();
      }
      return _page(source, table, afterVersion, limit);
    } finally {
      inFlight--;
    }
  }

  @override
  Future<ServerRowFetch> fetchRow(String t, String tenant, String id) async =>
      const ServerRowAbsent();

  @override
  Future<List<Map<String, dynamic>>> fetchLivePage({
    required String table,
    required String tenantId,
    required int afterVersion,
    required int limit,
  }) =>
      _fetch('live', liveRows, table, afterVersion, limit);

  @override
  Future<List<Map<String, dynamic>>> fetchTombstonePage({
    required String table,
    required String tenantId,
    required int afterVersion,
    required int limit,
  }) =>
      _fetch('tomb', tombRows, table, afterVersion, limit);
}

adb.AppDatabase _db() {
  final db = adb.AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  return db;
}

SyncEngine _engine(
  adb.AppDatabase db,
  _FakeTransport t, {
  int pullConcurrency = 6,
  int pullPageSize = 2,
  int pullMaxPages = 2,
}) {
  final engine = SyncEngine(
    db: db,
    tenantId: 't1',
    transport: t,
    isOnlineOverride: () async => true,
    periodicInterval: const Duration(minutes: 10),
    pullPageSize: pullPageSize,
    pullMaxPages: pullMaxPages,
    pullConcurrency: pullConcurrency,
    wakeBackoffBase: const Duration(milliseconds: 400),
    backlogWakeDelay: const Duration(milliseconds: 20),
  );
  addTearDown(engine.dispose);
  return engine;
}

Map<String, dynamic> _row(String id, int version) => {
      'id': id,
      'tenant_id': 't1',
      'name': 'نام $id',
      'title': 'عنوان $id',
      'code': 'C$id',
      'darja_id': 'd1',
      'class_id': 'c1',
      'student_id': 's1',
      'exam_id': 'e1',
      'invoice_id': 'i1',
      'book_id': 'b1',
      'date': '2026-12-14',
      'status': 'present',
      'amount': 100,
      'total': 100,
      'revision': 1,
      'server_version': version,
      'updated_at': '2026-12-14T10:00:00Z',
    };

Future<int?> _watermark(adb.AppDatabase db, String key) async {
  final rows = await db.customSelect(
    'SELECT last_server_version AS v FROM sync_state '
    'WHERE entity = ? AND tenant_id = ?',
    variables: [Variable.withString(key), Variable.withString('t1')],
  ).get();
  if (rows.isEmpty) return null;
  return (rows.first.data['v'] as num?)?.toInt();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('NEW-H2 bounded-concurrency pull', () {
    test('rank groups: every pull entity once, parents before dependents', () {
      final groups = pullEntityRankGroups();
      final flat = [for (final g in groups) ...g];
      expect(flat.length, 18);
      expect(flat.toSet().length, 18, reason: 'no entity twice');
      int groupOf(String e) => groups.indexWhere((g) => g.contains(e));
      // FK parents strictly earlier than dependents.
      expect(groupOf('darjas'), lessThan(groupOf('classes')));
      expect(groupOf('classes'), lessThan(groupOf('students')));
      expect(groupOf('students'), lessThan(groupOf('attendance')));
      expect(groupOf('students'), lessThan(groupOf('invoices')));
      expect(groupOf('invoices'), lessThan(groupOf('payments')));
      expect(groupOf('invoices'), lessThan(groupOf('invoice_items')));
      expect(groupOf('exams'), lessThan(groupOf('results')));
      expect(groupOf('library_books'), lessThan(groupOf('book_issues')));
      expect(groupOf('accounts'), lessThan(groupOf('transactions')));
    });

    test(
        'idle cycle: 36 fetches overlap but never exceed the bound; '
        'dependent entity starts only after parent group finished', () async {
      final db = _db();
      final t = _FakeTransport()..delay = const Duration(milliseconds: 30);
      final engine = _engine(db, t, pullConcurrency: 3);

      await engine.pullOnce();

      expect(t.fetches, 36, reason: '18 entities × live+tombstone');
      expect(t.maxInFlight, lessThanOrEqualTo(3),
          reason: 'concurrency bound respected');
      expect(t.maxInFlight, greaterThanOrEqualTo(2),
          reason: 'fetches actually overlap (was fully serial)');
      // Rank barrier: students (rank 2) fetch starts after every
      // rank-0/1 entity's live+tombstone fetches have started, and
      // payments (rank 4) after students.
      final starts = t.fetchStarts;
      int first(String s) => starts.indexOf(s);
      expect(first('live:students'), greaterThan(first('tomb:classes')));
      expect(first('live:students'), greaterThan(first('tomb:darjas')));
      expect(first('live:payments'), greaterThan(first('tomb:students')));
      expect(first('live:results'), greaterThan(first('tomb:exams')));
      expect(engine.pullBacklogPending, isFalse);
    });

    test('concurrency 1 restores the serial pull', () async {
      final db = _db();
      final t = _FakeTransport()..delay = const Duration(milliseconds: 5);
      final engine = _engine(db, t, pullConcurrency: 1);

      await engine.pullOnce();

      expect(t.fetches, 36);
      expect(t.maxInFlight, 1);
    });

    test(
        'watermarks unchanged under concurrency: capped live pass, '
        'tombstone beyond cap, other entities landing in parallel', () async {
      final db = _db();
      final t = _FakeTransport()..delay = const Duration(milliseconds: 10);
      // Students: 6 live rows, cap is 2×2=4/cycle; tombstone at 100.
      t.liveRows['students'] = [for (var i = 1; i <= 6; i++) _row('s$i', i)];
      t.tombRows['students'] = [
        {'id': 'ghost', 'server_version': 100},
      ];
      // Same-rank neighbours + parents/dependents with real rows, so
      // applies interleave with the capped entity.
      t.liveRows['darjas'] = [_row('d1', 1)];
      t.liveRows['classes'] = [_row('c1', 1)];
      t.liveRows['attendance'] = [_row('a1', 1), _row('a2', 2)];
      t.liveRows['invoices'] = [_row('i1', 1)];
      t.liveRows['payments'] = [_row('p1', 1)];
      final engine = _engine(db, t);

      await engine.pullOnce();
      expect(await _watermark(db, 'students'), 4,
          reason: 'live watermark stops at fetched range (Wave F N1)');
      expect(await _watermark(db, 'students#tomb'), 100);
      expect(engine.pullBacklogPending, isTrue,
          reason: 'capped pass leaves honest backlog state');
      expect(await LocalRows.byId(db, 'students', 't1', 's5'), isNull);
      expect(await LocalRows.byId(db, 'attendance_records', 't1', 'a2'),
          isNotNull);
      expect(await LocalRows.byId(db, 'payments', 't1', 'p1'), isNotNull);

      await engine.pullOnce();
      expect(await _watermark(db, 'students'), 6);
      expect(await LocalRows.byId(db, 'students', 't1', 's5'), isNotNull,
          reason: 'resumed, not skipped');
      expect(await LocalRows.byId(db, 'students', 't1', 's6'), isNotNull);
      expect(engine.pullBacklogPending, isFalse, reason: 'converged');
    });

    test(
        'capped multi-entity backlog re-wakes promptly and converges '
        'without waiting for the periodic timer', () async {
      final db = _db();
      final t = _FakeTransport();
      // Two entities capped at 4/cycle with 9 rows each: needs
      // 3 cycles; periodic is 10 min, backlog wake is 20 ms.
      t.liveRows['students'] = [for (var i = 1; i <= 9; i++) _row('s$i', i)];
      t.liveRows['attendance'] = [
        for (var i = 1; i <= 9; i++) _row('a$i', i),
      ];
      final engine = _engine(db, t);
      engine.start();

      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (DateTime.now().isBefore(deadline)) {
        if (await _watermark(db, 'students') == 9 &&
            await _watermark(db, 'attendance') == 9 &&
            !engine.pullBacklogPending) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(await _watermark(db, 'students'), 9,
          reason: 'backlog re-wake drained students');
      expect(await _watermark(db, 'attendance'), 9);
      expect(engine.pullBacklogPending, isFalse);
      expect(await LocalRows.byId(db, 'students', 't1', 's9'), isNotNull);
    });

    test('auth failure pauses pull and starts no dependent entities', () async {
      final db = _db();
      final t = _FakeTransport()..authFailTables.add('darjas');
      // Serial bound makes the stop point deterministic: darjas is
      // the first rank-0 entity.
      final engine = _engine(db, t, pullConcurrency: 1);

      await engine.pullOnce();

      expect(engine.authPaused, isTrue);
      expect(t.fetchStarts, ['live:darjas'],
          reason: 'nothing else started after the auth failure');
    });

    test('one entity failing does not abort its rank siblings', () async {
      final db = _db();
      final t = _FakeTransport();
      // Corrupt students row (tenant mismatch → quarantine, not
      // abort) plus a good sibling/dependent set.
      t.liveRows['students'] = [
        {..._row('bad', 1), 'tenant_id': 'other'},
        _row('good', 2),
      ];
      t.liveRows['attendance'] = [_row('a1', 1)];
      final engine = _engine(db, t);

      await engine.pullOnce();

      expect(await LocalRows.byId(db, 'students', 't1', 'good'), isNotNull);
      expect(await LocalRows.byId(db, 'attendance_records', 't1', 'a1'),
          isNotNull);
      expect(await engine.pullQuarantineCount(), 1,
          reason: 'bad row quarantined, count honest');
      expect(await _watermark(db, 'students'), 2,
          reason: 'watermark advanced past quarantined row');
    });
  });
}
