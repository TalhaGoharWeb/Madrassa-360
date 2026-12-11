/// Phase 7 — SyncEngine public connectivity state.
///
/// The engine has listened to connectivity since phase 5 but never
/// exposed it. [SyncEngine.isOnlineStream] / [isOnlineValue] feed the
/// shell badge; sync logic itself is unchanged. These tests prove the
/// stream against a REAL in-memory Drift database with the
/// [isOnlineOverride] seam (no platform channel, no live server).

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/sync/sync_engine.dart';
import 'package:madrasa_360/data/local/app_database.dart' as adb;

adb.AppDatabase _openTestDb() {
  final db = adb.AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  return db;
}

void main() {
  // SyncEngine.start() subscribes to Connectivity().onConnectivityChanged,
  // which needs the platform-channel binding even though the override
  // answers the actual check.
  TestWidgetsFlutterBinding.ensureInitialized();

  test('isOnlineStream seeds from the override and reports the value',
      () async {
    final db = _openTestDb();
    final engine = SyncEngine(
      db: db,
      tenantId: 't1',
      isOnlineOverride: () async => true,
    );
    addTearDown(engine.dispose);

    engine.start();
    // The seed check runs in start(); the first stream event is the
    // seeded value (no connectivity change needed).
    final first = await engine.isOnlineStream.first;
    expect(first, isTrue);
    expect(engine.isOnlineValue, isTrue);
  });

  test('isOnlineStream seeds false when the override reports offline',
      () async {
    final db = _openTestDb();
    final engine = SyncEngine(
      db: db,
      tenantId: 't1',
      isOnlineOverride: () async => false,
    );
    addTearDown(engine.dispose);

    engine.start();
    final first = await engine.isOnlineStream.first;
    expect(first, isFalse);
    expect(engine.isOnlineValue, isFalse);
  });

  test('isOnlineValue is null until start() runs', () {
    final db = _openTestDb();
    final engine = SyncEngine(
      db: db,
      tenantId: 't1',
      isOnlineOverride: () async => true,
    );
    addTearDown(engine.dispose);

    expect(engine.isOnlineValue, isNull);
  });
}
