part of 'app_database.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from app_database.dart; behaviour unchanged.

// ─────────────────────────────────────────────
// Notification DAOs (Phase 6 / Worker 2)
// ─────────────────────────────────────────────

@DriftAccessor(tables: [Notifications])
class NotificationsDao extends DatabaseAccessor<AppDatabase>
    with _$NotificationsDaoMixin {
  NotificationsDao(super.db);

  Future<void> insert(NotificationsCompanion entry) =>
      into(db.notifications).insert(entry);

  Future<LocalNotificationRow?> getById(String id, String tenantId) =>
      (select(db.notifications)
            ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
          .getSingleOrNull();

  /// Inbox: the user's own notifications + tenant broadcasts (user_id NULL),
  /// newest first.
  Future<List<LocalNotificationRow>> listInbox(
          String tenantId, String userId) =>
      (select(db.notifications)
            ..where((t) =>
                t.tenantId.equals(tenantId) &
                (t.userId.equals(userId) | t.userId.isNull()))
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.createdAt, mode: OrderingMode.desc)
            ]))
          .get();

  Stream<List<LocalNotificationRow>> watchInbox(
          String tenantId, String userId) =>
      (select(db.notifications)
            ..where((t) =>
                t.tenantId.equals(tenantId) &
                (t.userId.equals(userId) | t.userId.isNull()))
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.createdAt, mode: OrderingMode.desc)
            ]))
          .watch();

  /// Unread badge count (own + broadcasts).
  Stream<int> watchUnreadCount(String tenantId, String userId) {
    // One expression instance, reused for addColumns + read (drift
    // keys TypedResult rows by the expression object).
    final countExp = db.notifications.id.count();
    final query = selectOnly(db.notifications)
      ..addColumns([countExp])
      ..where(db.notifications.tenantId.equals(tenantId) &
          (db.notifications.userId.equals(userId) |
              db.notifications.userId.isNull()) &
          db.notifications.readAt.isNull());
    return query.watchSingle().map((row) => row.read(countExp) ?? 0);
  }

  Future<void> markRead(String id, String tenantId, int readAtMs) =>
      (update(db.notifications)
            ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
          .write(NotificationsCompanion(readAt: Value(readAtMs)));

  /// Marks every unread inbox row (own + broadcasts) as read.
  Future<void> markAllRead(String tenantId, String userId, int readAtMs) =>
      (update(db.notifications)
            ..where((t) =>
                t.tenantId.equals(tenantId) &
                (t.userId.equals(userId) | t.userId.isNull()) &
                t.readAt.isNull()))
          .write(NotificationsCompanion(readAt: Value(readAtMs)));

  /// Clears all notification rows for one tenant (logout / tenant switch).
  Future<void> clearTenant(String tenantId) =>
      (delete(db.notifications)..where((t) => t.tenantId.equals(tenantId)))
          .go();
}

@DriftAccessor(tables: [NotificationOutbox])
class NotificationOutboxDao extends DatabaseAccessor<AppDatabase>
    with _$NotificationOutboxDaoMixin {
  NotificationOutboxDao(super.db);

  Future<void> enqueue(NotificationOutboxCompanion entry) =>
      into(db.notificationOutbox).insert(entry);

  /// Rows due for dispatch: pending, or failed whose backoff expired.
  Future<List<NotificationOutboxEntry>> dueRows(String tenantId, int nowMs) =>
      (select(db.notificationOutbox)
            ..where((t) =>
                t.tenantId.equals(tenantId) &
                ((t.status.equals('pending')) |
                    (t.status.equals('failed') &
                        t.nextRetryAt.isNotNull() &
                        t.nextRetryAt.isSmallerOrEqualValue(nowMs))))
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.createdAt, mode: OrderingMode.asc)
            ]))
          .get();

  Future<void> markSending(String id) =>
      (update(db.notificationOutbox)..where((t) => t.id.equals(id)))
          .write(const NotificationOutboxCompanion(status: Value('sending')));

  Future<void> markSent(String id) =>
      (update(db.notificationOutbox)..where((t) => t.id.equals(id))).write(
          const NotificationOutboxCompanion(
              status: Value('sent'), lastError: Value(null)));

  Future<void> markSkipped(String id, String reason) =>
      (update(db.notificationOutbox)..where((t) => t.id.equals(id))).write(
          NotificationOutboxCompanion(
              status: const Value('skipped'), lastError: Value(reason)));

  /// NULL [nextRetryAtMs] is never passed by the dispatcher — NULL means
  /// "due now" (see dueRows); the dispatcher parks exhausted rows with a
  /// far-future timestamp instead.
  Future<void> markFailed(
          String id, int attempts, int nextRetryAtMs, String error) =>
      (update(db.notificationOutbox)..where((t) => t.id.equals(id))).write(
          NotificationOutboxCompanion(
              status: const Value('failed'),
              attempts: Value(attempts),
              nextRetryAt: Value(nextRetryAtMs),
              lastError: Value(error)));

  /// Prunes old terminal rows (sent/skipped) to bound table growth.
  Future<void> pruneTerminal(String tenantId, int olderThanMs) =>
      (delete(db.notificationOutbox)
            ..where((t) =>
                t.tenantId.equals(tenantId) &
                t.status.isIn(['sent', 'skipped']) &
                t.createdAt.isSmallerThanValue(olderThanMs)))
          .go();

  /// Clears all outbox rows for one tenant (logout / tenant switch).
  Future<void> clearTenant(String tenantId) =>
      (delete(db.notificationOutbox)..where((t) => t.tenantId.equals(tenantId)))
          .go();

  /// Crash recovery: rows stuck in 'sending' (older than [olderThanMs],
  /// i.e. the process died mid-send) go back to 'failed' with an expired
  /// backoff so [dueRows] picks them up again.
  Future<void> reclaimStaleSending(String tenantId, int olderThanMs) =>
      (update(db.notificationOutbox)
            ..where((t) =>
                t.tenantId.equals(tenantId) &
                t.status.equals('sending') &
                t.createdAt.isSmallerThanValue(olderThanMs)))
          .write(NotificationOutboxCompanion(
        status: const Value('failed'),
        nextRetryAt: Value(olderThanMs),
        lastError: const Value('reclaimed: stuck in sending'),
      ));
}

@DriftAccessor(tables: [NotificationPreferences])
class NotificationPreferencesDao extends DatabaseAccessor<AppDatabase>
    with _$NotificationPreferencesDaoMixin {
  NotificationPreferencesDao(super.db);

  /// Upsert a preference row.
  Future<void> set(NotificationPreferencesCompanion entry) =>
      into(db.notificationPreferences).insertOnConflictUpdate(entry);

  /// Raw row, or null when the user never touched this channel
  /// (null = ENABLED by the default-on contract).
  Future<LocalNotificationPreference?> get(
          String userId, String tenantId, String channel) =>
      (select(db.notificationPreferences)
            ..where((t) =>
                t.userId.equals(userId) &
                t.tenantId.equals(tenantId) &
                t.channel.equals(channel)))
          .getSingleOrNull();

  Stream<List<LocalNotificationPreference>> watchAll(
          String userId, String tenantId) =>
      (select(db.notificationPreferences)
            ..where(
                (t) => t.userId.equals(userId) & t.tenantId.equals(tenantId)))
          .watch();

  /// Clears all preference rows for one tenant (logout / tenant switch).
  Future<void> clearTenant(String tenantId) =>
      (delete(db.notificationPreferences)
            ..where((t) => t.tenantId.equals(tenantId)))
          .go();
}
