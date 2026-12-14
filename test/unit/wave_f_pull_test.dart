// Wave F pull regressions (deep audit 2026-12-14, Area 2):
//
//   * N1 — pull watermark jumped over un-pulled rows: live pass
//     capped at 10,000/entity, tombstone pass set the single
//     watermark to max(live, tombstone), so live rows between the
//     cap and a later tombstone were never fetched. Live and
//     tombstone watermarks are now split, neither advances past
//     its fetched range, capped passes resume next cycle, and
//     pre-split state heals by re-pulling the entity.
//   * Wake loop — due queue rows re-woke sync every 1 s even when
//     offline / server-outdated (full pull ~1×/s). Prompt re-wake
//     now requires progress; otherwise exponential backoff.
//   * Pull quarantine had a badge count but no replay. Replay
//     re-applies stored payloads, clears on success, keeps the
//     count honest on failure, and never clobbers protected rows.

import 'dart:convert';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/sync/sync_engine.dart';
import 'package:madrasa_360/data/local/app_database.dart' as adb;

class _FakeTransport implements SyncTransport {
  Future<Map<String, dynamic>?> Function(Map<String, Object?>)? onApply;
  final Map<String, List<Map<String, dynamic>>> liveRows = {};
  final Map<String, List<Map<String, dynamic>>> tombRows = {};
  int liveFetches = 0;

  @override
  Future<Map<String, dynamic>?> applyOp(Map<String, Object?> params) async {
    if (onApply != null) return onApply!(params);
    return {'ok': true, 'new_revision': 1};
  }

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

  @override
  Future<ServerRowFetch> fetchRow(String t, String tenant, String id) async =>
      const ServerRowAbsent();

  @override
  Future<List<Map<String, dynamic>>> fetchLivePage({
    required String table,
    required String tenantId,
    required int afterVersion,
    required int limit,
  }) async {
    liveFetches++;
    return _page(liveRows, table, afterVersion, limit);
  }

  @override
  Future<List<Map<String, dynamic>>> fetchTombstonePage({
    required String table,
    required String tenantId,
    required int afterVersion,
    required int limit,
  }) async =>
      _page(tombRows, table, afterVersion, limit);
}

adb.AppDatabase _db() {
  final db = adb.AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  return db;
}

/// Small injected cap: 2 rows/page × 2 pages = 4 rows/entity/cycle.
SyncEngine _engine(
  adb.AppDatabase db,
  _FakeTransport t, {
  Future<bool> Function()? online,
  Duration wakeBackoffBase = const Duration(milliseconds: 400),
  Duration backlogWakeDelay = const Duration(milliseconds: 20),
}) {
  final engine = SyncEngine(
    db: db,
    tenantId: 't1',
    transport: t,
    isOnlineOverride: online ?? () async => true,
    periodicInterval: const Duration(minutes: 10),
    pullPageSize: 2,
    pullMaxPages: 2,
    wakeBackoffBase: wakeBackoffBase,
    backlogWakeDelay: backlogWakeDelay,
  );
  addTearDown(engine.dispose);
  return engine;
}

Map<String, dynamic> _student(String id, int version, {String? name}) => {
      'id': id,
      'tenant_id': 't1',
      'name': name ?? 'طالب علم $id',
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

Future<void> _insertLocalStudent(adb.AppDatabase db, String id) =>
    SyncEngine.writeLocalRow(
      db,
      table: 'students',
      id: id,
      tenantId: 't1',
      indexed: {'name': 'مقامی $id'},
      data: {'id': id, 'tenant_id': 't1', 'name': 'مقامی $id'},
    );

Future<void> _waitFor(bool Function() condition, String what) async {
  for (var i = 0; i < 100; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  fail('timed out waiting for $what');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('N1 split pull watermarks', () {
    test(
      'capped live pass: tombstone beyond cap does not jump live '
      'watermark; next cycle converges',
      () async {
        final db = _db();
        final t = _FakeTransport();
        t.liveRows['students'] = [
          for (var i = 1; i <= 6; i++) _student('s$i', i),
        ];
        // Tombstone far beyond the live cap (4 rows this cycle).
        t.tombRows['students'] = [
          {'id': 'ghost', 'server_version': 100},
        ];
        final engine = _engine(db, t);

        await engine.pullOnce();
        expect(await _watermark(db, 'students'), 4,
            reason: 'live watermark stops at fetched range');
        expect(await _watermark(db, 'students#tomb'), 100,
            reason: 'tombstone watermark tracked separately');
        expect(engine.debugPullBacklogPending, isTrue);
        expect(await LocalRows.byId(db, 'students', 't1', 's4'), isNotNull);
        expect(await LocalRows.byId(db, 'students', 't1', 's5'), isNull,
            reason: 'beyond cap — not fetched yet, not skipped');

        await engine.pullOnce();
        expect(await LocalRows.byId(db, 'students', 't1', 's5'), isNotNull,
            reason: 'resumed from live watermark, row not lost');
        expect(await LocalRows.byId(db, 'students', 't1', 's6'), isNotNull);
        expect(await _watermark(db, 'students'), 6);
        expect(await _watermark(db, 'students#tomb'), 100);
        expect(engine.debugPullBacklogPending, isFalse, reason: 'converged');
      },
    );

    test('capped tombstone pass resumes; live watermark untouched', () async {
      final db = _db();
      final t = _FakeTransport();
      for (var i = 10; i <= 15; i++) {
        await _insertLocalStudent(db, 'd$i');
      }
      t.liveRows['students'] = [_student('alive', 50)];
      t.tombRows['students'] = [
        for (var i = 10; i <= 15; i++) {'id': 'd$i', 'server_version': i},
      ];
      final engine = _engine(db, t);

      await engine.pullOnce();
      expect(await _watermark(db, 'students'), 50);
      expect(await _watermark(db, 'students#tomb'), 13,
          reason: 'tombstone pass capped at 4, resumes next cycle');
      expect(engine.debugPullBacklogPending, isTrue);
      expect(await LocalRows.byId(db, 'students', 't1', 'd14'), isNotNull);

      await engine.pullOnce();
      expect(await _watermark(db, 'students#tomb'), 15);
      expect(await _watermark(db, 'students'), 50,
          reason: 'tombstone pass never moves live watermark');
      expect(await LocalRows.byId(db, 'students', 't1', 'd14'), isNull);
      expect(await LocalRows.byId(db, 'students', 't1', 'd15'), isNull);
      expect(await LocalRows.byId(db, 'students', 't1', 'alive'), isNotNull);
      expect(engine.debugPullBacklogPending, isFalse);
    });

    test('pre-split watermark heals by re-pulling the entity', () async {
      final db = _db();
      final t = _FakeTransport();
      // Legacy state: single watermark already jumped to 100, live
      // rows at 10/20 were skipped by the old max() rule.
      await db.customInsert(
        'INSERT INTO sync_state (entity, tenant_id, '
        'last_server_version, last_pull_at) VALUES (?, ?, ?, ?)',
        variables: [
          Variable.withString('students'),
          Variable.withString('t1'),
          Variable.withInt(100),
          Variable.withInt(0),
        ],
      );
      t.liveRows['students'] = [_student('lost1', 10), _student('lost2', 20)];
      t.tombRows['students'] = [
        {'id': 'ghost', 'server_version': 30},
      ];
      final engine = _engine(db, t);

      await engine.pullOnce();
      expect(await LocalRows.byId(db, 'students', 't1', 'lost1'), isNotNull,
          reason: 'jumped-over row recovered by heal re-pull');
      expect(await LocalRows.byId(db, 'students', 't1', 'lost2'), isNotNull);
      expect(await _watermark(db, 'students'), 20);
      expect(await _watermark(db, 'students#tomb'), 30);
    });
  });

  group('wake loop backoff', () {
    test('computeWakeDelayMs: progress fast, no-progress backs off', () {
      int? delay({
        bool backlog = true,
        bool fast = false,
        bool auth = false,
        int streak = 1,
        int? nextRetry,
      }) =>
          computeWakeDelayMs(
            backlog: backlog,
            fastEligible: fast,
            authPaused: auth,
            noProgressStreak: streak,
            nextRetryInMs: nextRetry,
            periodicMs: 300000,
          );

      expect(delay(fast: true), 1000, reason: 'progress earns prompt wake');
      expect(delay(streak: 1), 5000);
      expect(delay(streak: 2), 10000);
      expect(delay(streak: 3), 20000);
      expect(delay(streak: 99), 300000, reason: 'capped at periodic');
      expect(delay(auth: true, fast: true), isNull,
          reason: 'auth pause waits for re-login, not a timer');
      expect(delay(backlog: false, nextRetry: 7000), 7000);
      expect(delay(backlog: false), isNull);
    });

    test('offline due work backs off instead of waking every second', () async {
      final db = _db();
      final t = _FakeTransport();
      await SyncQueue.enqueue(
        db,
        tenantId: 't1',
        entity: 'students',
        entityId: 's1',
        operation: 'create',
        payload: {'id': 's1', 'tenant_id': 't1', 'name': 'احمد'},
        baseRevision: 0,
      );
      var onlineChecks = 0;
      final engine = _engine(
        db,
        t,
        online: () async {
          onlineChecks++;
          return false;
        },
      );
      engine.start();
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(engine.debugNextWakeDelay, const Duration(milliseconds: 400),
          reason: 'first offline wake uses backoff base, not 1s loop');
      final checksAfterFirst = onlineChecks;
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(engine.debugNextWakeDelay, const Duration(milliseconds: 800),
          reason: 'second no-progress wake doubles');
      expect(onlineChecks - checksAfterFirst, lessThanOrEqualTo(2),
          reason: 'no 1s re-check loop while offline');
      expect(t.liveFetches, 0, reason: 'offline never pulls');
    });

    test('server-outdated due work does not full-pull in a loop', () async {
      final db = _db();
      final t = _FakeTransport();
      t.onApply = (_) async => throw const SyncRpcMissingException();
      await SyncQueue.enqueue(
        db,
        tenantId: 't1',
        entity: 'students',
        entityId: 's1',
        operation: 'create',
        payload: {'id': 's1', 'tenant_id': 't1', 'name': 'احمد'},
        baseRevision: 0,
      );
      final engine = _engine(db, t);
      engine.start();
      await _waitFor(() => engine.serverOutdated, 'server outdated');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(engine.debugNextWakeDelay, const Duration(milliseconds: 400),
          reason: 'no-progress cycle backs off, no prompt re-wake');
      final fetches = t.liveFetches;
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(t.liveFetches, fetches,
          reason: 'no repeated full pull while server-outdated');
    });

    test('capped pull backlog re-wakes on progress and converges', () async {
      final db = _db();
      final t = _FakeTransport();
      t.liveRows['students'] = [
        for (var i = 1; i <= 6; i++) _student('s$i', i),
      ];
      final engine = _engine(db, t);
      engine.start();
      // First cycle caps at 4; progress earns the prompt wake that
      // fetches s5/s6 without any manual trigger.
      var converged = false;
      for (var i = 0; i < 100 && !converged; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        converged = await LocalRows.byId(db, 'students', 't1', 's6') != null;
      }
      expect(converged, isTrue, reason: 'backlog wake drained the cap');
      expect(await _watermark(db, 'students'), 6);
    });
  });

  group('pull quarantine replay', () {
    Future<void> seedOldQuarantine(
      adb.AppDatabase db,
      List<Map<String, dynamic>> payloads,
    ) async {
      // Pre-Wave-F schema: no attempts/last_attempt_at columns.
      await db.customStatement(
        'CREATE TABLE IF NOT EXISTS sync_pull_quarantine ('
        'tenant_id TEXT NOT NULL, entity TEXT NOT NULL, '
        'entity_id TEXT NOT NULL, server_version INTEGER, '
        'payload_json TEXT NOT NULL, error TEXT, '
        'created_at INTEGER NOT NULL, '
        'PRIMARY KEY (tenant_id, entity, entity_id))',
      );
      for (final payload in payloads) {
        await db.customInsert(
          'INSERT INTO sync_pull_quarantine (tenant_id, entity, '
          'entity_id, server_version, payload_json, error, created_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?)',
          variables: [
            Variable.withString('t1'),
            Variable.withString('students'),
            Variable.withString('${payload['id']}'),
            Variable.withInt((payload['server_version'] as num?)?.toInt() ?? 0),
            Variable.withString(jsonEncode(payload)),
            Variable.withString('old failure'),
            Variable.withInt(1000),
          ],
        );
      }
    }

    test('replay clears good rows, keeps bad + protected honest', () async {
      final db = _db();
      final t = _FakeTransport();
      await seedOldQuarantine(db, [
        _student('q1', 10),
        {..._student('q2', 11), 'name': null}, // still unappliable
        _student('q3', 12),
      ]);
      // q3 has unpushed local work — replay must not clobber it.
      await SyncQueue.enqueue(
        db,
        tenantId: 't1',
        entity: 'students',
        entityId: 'q3',
        operation: 'update',
        payload: {'id': 'q3', 'tenant_id': 't1', 'name': 'مقامی'},
        baseRevision: 1,
      );
      final engine = _engine(db, t);

      final result = await engine.replayPullQuarantine();
      expect(result.attempted, 3);
      expect(result.cleared, 1);
      expect(result.stillQuarantined, 1);
      expect(result.skippedProtected, 1);
      expect(result.urduSummary, contains('رکی ہوئی'));
      expect(await LocalRows.byId(db, 'students', 't1', 'q1'), isNotNull);
      expect(await engine.pullQuarantineCount(), 2,
          reason: 'badge count stays honest');

      final entries = await engine.pullQuarantineEntries();
      final q2 = entries.singleWhere((e) => e.entityId == 'q2');
      expect(q2.attempts, 1, reason: 'old table gained attempts column');
      expect(q2.createdAtMs, 1000, reason: 'original created_at kept');
      expect(q2.error, isNotNull);

      // Once local work is gone, the protected row replays cleanly.
      await db.customStatement('DELETE FROM sync_queue');
      final second = await engine.replayPullQuarantine(entityId: 'q3');
      expect(second.cleared, 1);
      expect(await LocalRows.byId(db, 'students', 't1', 'q3'), isNotNull);
      expect(await engine.pullQuarantineCount(), 1);
    });

    test('tombstone payload replay deletes and clears', () async {
      final db = _db();
      final t = _FakeTransport();
      await _insertLocalStudent(db, 'gone1');
      await seedOldQuarantine(db, [
        {
          'id': 'gone1',
          'tenant_id': 't1',
          'server_version': 40,
          'deleted_at': '2026-12-14T11:00:00Z',
        },
      ]);
      final engine = _engine(db, t);
      final result = await engine.replayPullQuarantine();
      expect(result.cleared, 1);
      expect(await LocalRows.byId(db, 'students', 't1', 'gone1'), isNull);
      expect(await engine.pullQuarantineCount(), 0);
    });

    test('auto-replay once per session; new session retries', () async {
      final db = _db();
      final t = _FakeTransport();
      t.liveRows['students'] = [
        {..._student('bad1', 10), 'name': null},
      ];
      final engine = _engine(db, t);
      await engine.pullOnce();
      expect(await engine.pullQuarantineCount(), 1);
      var entries = await engine.pullQuarantineEntries();
      expect(entries.single.attempts, 1,
          reason: 'one automatic replay attempt in the same pull');

      // Cause fixed (payload corrected): same session does not
      // retry on every pull…
      await db.customUpdate(
        'UPDATE sync_pull_quarantine SET payload_json = ?',
        variables: [Variable.withString(jsonEncode(_student('bad1', 10)))],
      );
      await engine.pullOnce();
      expect(await engine.pullQuarantineCount(), 1);

      // …but a new engine session (app restart / tenant switch)
      // replays automatically and the row lands.
      final engine2 = _engine(db, t);
      await engine2.pullOnce();
      expect(await engine2.pullQuarantineCount(), 0);
      expect(await LocalRows.byId(db, 'students', 't1', 'bad1'), isNotNull);
      entries = await engine2.pullQuarantineEntries();
      expect(entries, isEmpty);
    });
  });
}
