// REG-P1-003 / REG-P1-004 / REG-P2-035 — sync honesty UI widget tests.
//
//   * (a) the shell's sync-status button shows the unresolved
//     conflict + dead-letter count and navigates to ConflictReviewScreen
//     (REG-P1-003 — the entry point is reachable);
//   * (b) the re-login banner appears while the auth-pause flag is set
//     and disappears once re-auth clears it; the server-outdated banner
//     behaves the same way (REG-P1-004 / REG-P2-035).
//
// The shell is pumped with the same honest empty-state overrides as the
// Phase 12 a11y tests (fake auth repo, tenant t1, no roles/permissions).
// The banner tests use a REAL SyncEngine on a REAL in-memory Drift
// database with a scripted transport, so the flag -> provider -> banner
// chain is the production chain, not a stubbed boolean.

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:madrasa_360/core/sync/conflict_review_screen.dart';
import 'package:madrasa_360/core/sync/sync_engine.dart';
import 'package:madrasa_360/core/sync/sync_providers.dart';
import 'package:madrasa_360/core/services/role_service.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/data/local/app_database.dart' as adb;
import 'package:madrasa_360/presentation/shell/app_shell.dart';
import 'package:madrasa_360/providers/announcement_provider.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/tenant_branding_provider.dart';
import 'package:madrasa_360/core/notifications/notification_providers.dart';

import 'fake_auth_repository.dart';

/// Fake auth repo whose token refresh SUCCEEDS (the re-login happy path).
class _RefreshableFakeAuth extends FakeAuthRepository {
  var refreshCalls = 0;

  @override
  Future<void> refreshSession() async {
    refreshCalls++;
  }
}

/// Scriptable fake for [SyncTransport].
class _FakeSyncTransport implements SyncTransport {
  Future<Map<String, dynamic>?> Function(Map<String, Object?> params)? onApply;

  @override
  Future<Map<String, dynamic>?> applyOp(Map<String, Object?> params) async {
    if (onApply != null) return onApply!(params);
    return {'ok': true, 'new_revision': 1};
  }

  @override
  Future<ServerRowFetch> fetchRow(
          String table, String tenantId, String id) async =>
      const ServerRowAbsent();

  @override
  Future<List<Map<String, dynamic>>> fetchLivePage({
    required String table,
    required String tenantId,
    required int afterVersion,
    required int limit,
  }) async =>
      [];

  @override
  Future<List<Map<String, dynamic>>> fetchTombstonePage({
    required String table,
    required String tenantId,
    required int afterVersion,
    required int limit,
  }) async =>
      [];
}

const _attendanceConflict = SyncConflict(
  id: 1,
  tenantId: 't1',
  entity: 'attendance',
  entityId: 'att-1',
  localPayload: {
    'status': 'absent',
    'student_id': 's1',
    'date': '2026-12-10',
    '_op': 'update',
    '_reason': 'conflict_after_rebase',
    '_financial': false,
    '_operation_id': 'op-1',
  },
  serverPayload: {'status': 'present'},
  serverRevision: 5,
  resolved: false,
  createdAtMs: 1796000000000,
);

Future<void> _pumpShell(
  WidgetTester tester, {
  required List<Override> overrides,
}) async {
  tester.view.physicalSize = const Size(360, 740);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: const Directionality(
        textDirection: TextDirection.rtl,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          home: Scaffold(body: AppShell()),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await initializeDateFormatting('ur');
    await Supabase.initialize(
      url: 'http://127.0.0.1:54321',
      publishableKey: 'widget-test-anon-key',
    );
  });

  late FakeAuthRepository fakeAuth;
  setUp(() => fakeAuth = FakeAuthRepository());
  tearDown(() => fakeAuth.dispose());

  List<Override> baseOverrides({FakeAuthRepository? authRepo}) => [
        authRepositoryProvider.overrideWithValue(authRepo ?? fakeAuth),
        currentTenantIdProvider.overrideWithValue('t1'),
        tenantMembershipsProvider.overrideWith(
          (ref) async => [
            const TenantMembership(
              tenantId: 't1',
              role: 'teacher',
              tenantName: 'ٹیسٹ مدرسہ',
            ),
          ],
        ),
        tenantBrandingProvider
            .overrideWith((ref) async => TenantBranding.fallback()),
        unreadNotificationsCountProvider.overrideWith((ref) => Stream.value(0)),
        currentUserProvider.overrideWithValue(fakeTeacherUser()),
        activeRoleKeysProvider.overrideWithValue(const <String>[]),
        userPermissionsProvider.overrideWithValue(<String>{}),
        announcementListProvider.overrideWithValue(const []),
      ];

  /// Sync providers stubbed at the provider boundary (no engine, no DB).
  /// Phase 7: the badge also reads [pendingSyncCountProvider],
  /// [lastSyncAtProvider] and [isOnlineProvider] via [syncStatusProvider],
  /// so those are stubbed here too — the shell must never touch the real
  /// database in these tests.
  List<Override> stubbedSyncOverrides({
    List<SyncConflict> conflicts = const [],
    List<DeadLetter> deadLetters = const [],
    bool authRequired = false,
    bool serverOutdated = false,
    int pendingCount = 0,
    DateTime? lastSyncAt,
    bool isOnline = true,
  }) =>
      [
        syncConflictsProvider.overrideWith((ref) => Stream.value(conflicts)),
        syncDeadLettersProvider
            .overrideWith((ref) => Stream.value(deadLetters)),
        syncAuthRequiredProvider
            .overrideWith((ref) => Stream.value(authRequired)),
        syncServerOutdatedProvider
            .overrideWith((ref) => Stream.value(serverOutdated)),
        pendingSyncCountProvider
            .overrideWith((ref) => Stream.value(pendingCount)),
        lastSyncAtProvider.overrideWith((ref) => Stream.value(lastSyncAt)),
        isOnlineProvider.overrideWith((ref) => Stream.value(isOnline)),
        syncEngineProvider.overrideWithValue(null),
      ];

  group('REG-P1-003 — conflict review entry point', () {
    testWidgets('badge shows the conflict count and opens the review screen',
        (tester) async {
      await _pumpShell(
        tester,
        overrides: [
          ...baseOverrides(),
          ...stubbedSyncOverrides(conflicts: [_attendanceConflict]),
        ],
      );
      expect(tester.takeException(), isNull);

      // Badge on the shell button: 1 unresolved conflict.
      expect(
        find.descendant(
          of: find.byTooltip('ہم آہنگ'),
          matching: find.text('1'),
        ),
        findsOneWidget,
      );

      await tester.tap(find.byTooltip('ہم آہنگ'));
      await tester.pumpAndSettle();

      expect(find.byType(ConflictReviewScreen), findsOneWidget);
      // The parked attendance conflict is visible, with its merge-rule note.
      expect(find.text('حاضری'), findsOneWidget);
      expect(
        find.textContaining('تازہ ترین نشان جیتتا ہے'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('zero conflicts: no badge, button still opens the empty state',
        (tester) async {
      await _pumpShell(
        tester,
        overrides: [
          ...baseOverrides(),
          ...stubbedSyncOverrides(),
        ],
      );
      expect(tester.takeException(), isNull);

      expect(
        find.descendant(
          of: find.byTooltip('ہم آہنگ'),
          matching: find.text('0'),
        ),
        findsNothing,
      );

      await tester.tap(find.byTooltip('ہم آہنگ'));
      await tester.pumpAndSettle();

      expect(find.byType(ConflictReviewScreen), findsOneWidget);
      expect(find.text('کوئی تنازع نہیں'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('dead letters count toward the badge', (tester) async {
      await _pumpShell(
        tester,
        overrides: [
          ...baseOverrides(),
          ...stubbedSyncOverrides(
            deadLetters: const [
              DeadLetter(
                operationId: 'op-dead-1',
                tenantId: 't1',
                entity: 'students',
                entityId: 's1',
                operation: 'update',
                retryCount: 5,
                lastError: 'timeout',
                createdAtMs: 1796000000000,
              ),
            ],
          ),
        ],
      );

      expect(
        find.descendant(
          of: find.byTooltip('ہم آہنگ'),
          matching: find.text('1'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('Phase 7 — offline/sync badge states', () {
    testWidgets('offline: cloud_off icon, tooltip carries the pending count',
        (tester) async {
      await _pumpShell(
        tester,
        overrides: [
          ...baseOverrides(),
          ...stubbedSyncOverrides(isOnline: false, pendingCount: 3),
        ],
      );
      expect(tester.takeException(), isNull);

      expect(find.byTooltip('آف لائن — 3 زیر التواء'), findsOneWidget);
      expect(find.byIcon(Icons.cloud_off), findsOneWidget);
      expect(
        find.descendant(
          of: find.byTooltip('آف لائن — 3 زیر التواء'),
          matching: find.text('3'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('online with pending rows: sync icon, pending badge wins',
        (tester) async {
      await _pumpShell(
        tester,
        overrides: [
          ...baseOverrides(),
          ...stubbedSyncOverrides(
            isOnline: true,
            pendingCount: 2,
            conflicts: [_attendanceConflict],
          ),
        ],
      );
      expect(tester.takeException(), isNull);

      // Pending (2) wins over the review count (1 conflict).
      expect(
        find.byTooltip('2 زیر التواء — ہم آہنگ ہو رہا ہے'),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.sync), findsOneWidget);
      expect(
        find.descendant(
          of: find.byTooltip('2 زیر التواء — ہم آہنگ ہو رہا ہے'),
          matching: find.text('2'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('synced: cloud_done icon, last-sync time in the tooltip',
        (tester) async {
      final lastSync = DateTime(2026, 12, 12, 9, 30);
      await _pumpShell(
        tester,
        overrides: [
          ...baseOverrides(),
          ...stubbedSyncOverrides(isOnline: true, lastSyncAt: lastSync),
        ],
      );
      expect(tester.takeException(), isNull);

      expect(find.byTooltip('ہم آہنگ — آخری سنک 09:30'), findsOneWidget);
      expect(find.byIcon(Icons.cloud_done_outlined), findsOneWidget);
    });
  });

  group('REG-P1-004 / REG-P2-035 — sync pause banners', () {
    late adb.AppDatabase db;
    late _FakeSyncTransport transport;
    late SyncEngine engine;

    Future<SyncEngine> pausedEngine({
      required Object firstApplyError,
    }) async {
      db = adb.AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      transport = _FakeSyncTransport();
      var first = true;
      transport.onApply = (params) async {
        if (first) {
          first = false;
          throw firstApplyError;
        }
        return {'ok': true, 'new_revision': 2};
      };
      engine = SyncEngine(
        db: db,
        tenantId: 't1',
        transport: transport,
        isOnlineOverride: () async => true,
      );
      addTearDown(engine.dispose);
      await SyncQueue.enqueue(
        db,
        tenantId: 't1',
        entity: 'students',
        entityId: 's1',
        operation: 'update',
        payload: const {'name': 'Test'},
        baseRevision: 1,
      );
      await engine.pushOnce();
      return engine;
    }

    testWidgets('auth banner appears on 401 and clears after re-auth',
        (tester) async {
      final refreshFake = _RefreshableFakeAuth();
      addTearDown(refreshFake.dispose);
      await pausedEngine(firstApplyError: const SyncAuthException());
      expect(engine.authPaused, isTrue);

      await _pumpShell(
        tester,
        overrides: [
          ...baseOverrides(authRepo: refreshFake),
          appDatabaseProvider.overrideWith((ref) => db),
          syncEngineProvider.overrideWithValue(engine),
        ],
      );
      expect(tester.takeException(), isNull);

      // The re-login banner is visible while the queue is auth-paused.
      expect(find.textContaining('سیشن ختم'), findsOneWidget);
      expect(find.text('دوبارہ لاگ ان کریں'), findsOneWidget);

      await tester.tap(find.text('دوبارہ لاگ ان کریں'));
      await tester.pumpAndSettle();

      // Re-auth ran (token refresh) and the engine flag cleared — the
      // banner hides via the authResumed event, and the queue resumed.
      expect(refreshFake.refreshCalls, 1);
      expect(engine.authPaused, isFalse);
      expect(find.textContaining('سیشن ختم'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('server-outdated banner appears and clears on retry',
        (tester) async {
      await pausedEngine(firstApplyError: const SyncRpcMissingException());
      expect(engine.serverOutdated, isTrue);

      await _pumpShell(
        tester,
        overrides: [
          ...baseOverrides(),
          appDatabaseProvider.overrideWith((ref) => db),
          syncEngineProvider.overrideWithValue(engine),
        ],
      );
      expect(tester.takeException(), isNull);

      expect(find.textContaining('سرور اپ ڈیٹ'), findsOneWidget);
      expect(find.text('دوبارہ کوشش کریں'), findsOneWidget);

      await tester.tap(find.text('دوبارہ کوشش کریں'));
      await tester.pumpAndSettle();

      expect(engine.serverOutdated, isFalse);
      expect(find.textContaining('سرور اپ ڈیٹ'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
