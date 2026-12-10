part of 'app_database.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from app_database.dart; behaviour unchanged.

@DriftAccessor(tables: [PendingUploads])
class PendingUploadsDao extends DatabaseAccessor<AppDatabase>
    with _$PendingUploadsDaoMixin {
  PendingUploadsDao(super.db);

  Future<void> upsert(PendingUploadsCompanion entry) =>
      into(db.pendingUploads).insertOnConflictUpdate(entry);

  Future<LocalPendingUpload?> getById(String id, String tenantId) =>
      (select(db.pendingUploads)
            ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
          .getSingleOrNull();

  /// Atomically claims this tenant's pending uploads, oldest first,
  /// flipping them to `uploading` so concurrent workers never double-send.
  Future<List<LocalPendingUpload>> claimPending(String tenantId,
      {int limit = 10}) {
    return transaction(() async {
      final rows = await (select(db.pendingUploads)
            ..where(
                (t) => t.tenantId.equals(tenantId) & t.status.equals('pending'))
            ..orderBy([(t) => OrderingTerm(expression: t.createdAt)])
            ..limit(limit))
          .get();
      for (final row in rows) {
        await (update(db.pendingUploads)..where((t) => t.id.equals(row.id)))
            .write(const PendingUploadsCompanion(status: Value('uploading')));
      }
      return rows;
    });
  }

  Future<void> markDone(String id) async {
    await (update(db.pendingUploads)..where((t) => t.id.equals(id)))
        .write(const PendingUploadsCompanion(
      status: Value('done'),
      error: Value(null),
    ));
  }

  Future<void> markFailed(String id, String error) => transaction(() async {
        final row = await (select(db.pendingUploads)
              ..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (row == null) return;
        await (update(db.pendingUploads)..where((t) => t.id.equals(id)))
            .write(PendingUploadsCompanion(
          status: const Value('failed'),
          retryCount: Value(row.retryCount + 1),
          error: Value(error),
        ));
      });
}

// ─────────────────────────────────────────────
// Sync-engine DAOs
// ─────────────────────────────────────────────

@DriftAccessor(tables: [TenantSettingsCache])
class TenantSettingsDao extends DatabaseAccessor<AppDatabase>
    with _$TenantSettingsDaoMixin {
  TenantSettingsDao(super.db);

  Future<String?> getPayload(String tenantId) async {
    final row = await (select(db.tenantSettingsCache)
          ..where((t) => t.tenantId.equals(tenantId)))
        .getSingleOrNull();
    return row?.payload;
  }

  Future<void> setPayload(String tenantId, String payloadJson) =>
      into(db.tenantSettingsCache).insertOnConflictUpdate(
        TenantSettingsCacheCompanion(
          tenantId: Value(tenantId),
          payload: Value(payloadJson),
          cachedAt: Value(DateTime.now().millisecondsSinceEpoch),
        ),
      );

  /// Clears cached settings for one tenant (logout / tenant switch).
  Future<void> clear(String tenantId) => (delete(db.tenantSettingsCache)
        ..where((t) => t.tenantId.equals(tenantId)))
      .go();
}

@DriftAccessor(tables: [SyncQueue])
class SyncQueueDao extends DatabaseAccessor<AppDatabase>
    with _$SyncQueueDaoMixin {
  SyncQueueDao(super.db);

  static const List<String> validOperations = ['create', 'update', 'delete'];
  static const List<String> pendingStatuses = ['pending', 'failed'];

  /// Seconds to wait before retry N (index N-1), capped afterwards.
  static const List<int> _backoffSeconds = [
    60,
    300,
    900,
    3600,
    10800,
    21600,
    43200,
    86400
  ];

  Future<void> enqueue(SyncQueueCompanion entry) =>
      into(db.syncQueue).insert(entry);

  /// Applies the local change AND records the queue row in ONE transaction,
  /// so a crash can never leave a mutation without its queue entry (or
  /// vice versa).
  Future<void> enqueueInTransaction(
    SyncQueueCompanion entry,
    Future<void> Function() applyLocalChange,
  ) =>
      transaction(() async {
        await applyLocalChange();
        await into(db.syncQueue).insert(entry);
      });

  /// Claims up to [limit] due operations, oldest first (FIFO), flipping them
  /// to `in_progress` inside the same transaction — concurrent pumpers can
  /// never double-send the same row. Optionally scoped to one [entity].
  /// Only rows whose backoff has expired are eligible.
  Future<List<SyncQueueEntry>> claimNextBatch(
      {String? entity, int limit = 50}) {
    return transaction(() async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final query = select(db.syncQueue)
        ..where((q) =>
            q.syncStatus.equals('pending') |
            (q.syncStatus.equals('failed') &
                q.nextRetryAt.isSmallerOrEqualValue(now)))
        ..orderBy([(q) => OrderingTerm(expression: q.createdAt)])
        ..limit(limit);
      if (entity != null) {
        query.where((q) => q.entity.equals(entity));
      }
      final batch = await query.get();
      for (final row in batch) {
        await (update(db.syncQueue)
              ..where((q) => q.operationId.equals(row.operationId)))
            .write(const SyncQueueCompanion(syncStatus: Value('in_progress')));
      }
      return batch;
    });
  }

  Future<void> markDone(String operationId) async {
    await (update(db.syncQueue)
          ..where((q) => q.operationId.equals(operationId)))
        .write(const SyncQueueCompanion(syncStatus: Value('done')));
  }

  /// Deletes `done` rows older than [olderThanMs] (queue hygiene).
  /// Returns the number of rows removed.
  Future<int> purgeDone({required int olderThanMs}) => (delete(db.syncQueue)
        ..where((q) =>
            q.syncStatus.equals('done') &
            q.createdAt.isSmallerThanValue(olderThanMs)))
      .go();

  /// Records a failed push with exponential backoff. Returns the resulting
  /// status: `'failed'`, or `'dead_letter'` once [maxRetries] is exhausted.
  Future<String> markFailed(String operationId, String error,
      {int maxRetries = 8}) {
    return transaction(() async {
      final row = await (select(db.syncQueue)
            ..where((q) => q.operationId.equals(operationId)))
          .getSingleOrNull();
      if (row == null) return 'done';
      final attempts = row.retryCount + 1;
      final now = DateTime.now().millisecondsSinceEpoch;
      if (attempts >= maxRetries) {
        await (update(db.syncQueue)
              ..where((q) => q.operationId.equals(operationId)))
            .write(SyncQueueCompanion(
          syncStatus: const Value('dead_letter'),
          retryCount: Value(attempts),
          lastError: Value(error),
          nextRetryAt: const Value(null),
        ));
        return 'dead_letter';
      }
      final backoffIndex = attempts - 1 < _backoffSeconds.length
          ? attempts - 1
          : _backoffSeconds.length - 1;
      await (update(db.syncQueue)
            ..where((q) => q.operationId.equals(operationId)))
          .write(SyncQueueCompanion(
        syncStatus: const Value('failed'),
        retryCount: Value(attempts),
        lastError: Value(error),
        nextRetryAt: Value(now + _backoffSeconds[backoffIndex] * 1000),
      ));
      return 'failed';
    });
  }

  /// Moves a row straight to the dead-letter bucket (e.g. a poison payload
  /// the server will never accept).
  Future<void> deadLetter(String operationId, String reason) async {
    await (update(db.syncQueue)
          ..where((q) => q.operationId.equals(operationId)))
        .write(SyncQueueCompanion(
      syncStatus: const Value('dead_letter'),
      lastError: Value(reason),
      nextRetryAt: const Value(null),
    ));
  }

  /// Counts rows still needing a push for ONE tenant (pending + failed).
  /// The tenant filter makes cross-tenant leakage impossible here.
  Future<int> pendingCount(String tenantId) async {
    final count = db.syncQueue.operationId.count();
    final row = await (selectOnly(db.syncQueue)
          ..addColumns([count])
          ..where(db.syncQueue.tenantId.equals(tenantId) &
              db.syncQueue.syncStatus.isIn(pendingStatuses)))
        .getSingleOrNull();
    return row?.read(count) ?? 0;
  }

  /// Rows stuck in `in_progress` (e.g. after a crash) for one tenant —
  /// the sync engine reclaims these back to `pending`.
  Future<List<SyncQueueEntry>> listStuck(String tenantId) =>
      (select(db.syncQueue)
            ..where((q) =>
                q.tenantId.equals(tenantId) &
                q.syncStatus.equals('in_progress'))
            ..orderBy([(q) => OrderingTerm(expression: q.createdAt)]))
          .get();

  Future<void> reclaimStuck(String tenantId) async {
    await (update(db.syncQueue)
          ..where((q) =>
              q.tenantId.equals(tenantId) & q.syncStatus.equals('in_progress')))
        .write(const SyncQueueCompanion(syncStatus: Value('pending')));
  }
}

@DriftAccessor(tables: [SyncStates])
class SyncStateDao extends DatabaseAccessor<AppDatabase>
    with _$SyncStateDaoMixin {
  SyncStateDao(super.db);

  /// Pull watermark for (entity, tenant); 0 when never synced.
  Future<int> getWatermark(String entity, String tenantId) async {
    final row = await (select(db.syncStates)
          ..where((s) => s.entity.equals(entity) & s.tenantId.equals(tenantId)))
        .getSingleOrNull();
    return row?.lastServerVersion ?? 0;
  }

  Future<void> setWatermark(
          String entity, String tenantId, int serverVersion) =>
      into(db.syncStates).insertOnConflictUpdate(SyncStatesCompanion(
        entity: Value(entity),
        tenantId: Value(tenantId),
        lastServerVersion: Value(serverVersion),
        lastPullAt: Value(DateTime.now().millisecondsSinceEpoch),
      ));

  /// Drops all watermarks for one tenant (logout / tenant switch).
  Future<void> clearTenant(String tenantId) =>
      (delete(db.syncStates)..where((s) => s.tenantId.equals(tenantId))).go();
}

@DriftAccessor(tables: [SyncConflicts])
class SyncConflictDao extends DatabaseAccessor<AppDatabase>
    with _$SyncConflictDaoMixin {
  SyncConflictDao(super.db);

  Future<int> record(SyncConflictsCompanion entry) =>
      into(db.syncConflicts).insert(entry);

  Future<List<SyncConflictEntry>> listOpen(String tenantId) =>
      (select(db.syncConflicts)
            ..where((c) => c.tenantId.equals(tenantId) & c.resolved.equals(0))
            ..orderBy([
              (c) =>
                  OrderingTerm(expression: c.createdAt, mode: OrderingMode.desc)
            ]))
          .get();

  Future<void> resolve(int id) async {
    await (update(db.syncConflicts)..where((c) => c.id.equals(id)))
        .write(const SyncConflictsCompanion(resolved: Value(1)));
  }

  /// Clears all conflict rows for one tenant (logout / tenant switch).
  Future<void> clearTenant(String tenantId) =>
      (delete(db.syncConflicts)..where((c) => c.tenantId.equals(tenantId)))
          .go();
}
