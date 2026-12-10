part of 'app_database.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from app_database.dart; behaviour unchanged.

// ─────────────────────────────────────────────
// Notification tables (Phase 6 / Worker 2)
//
// Offline-first: notification records are created locally in the SAME
// transaction as the business write that triggers them (see
// lib/core/notifications/notification_triggers.dart), so recording a
// notification NEVER requires connectivity. The `notification_outbox`
// table is the per-channel dispatch queue drained by
// NotificationDispatcher when connectivity returns. These tables are
// intentionally OUTSIDE the 016 sync_apply contract (append-only,
// server-fanned-out events, not optimistic-concurrency rows).
// ─────────────────────────────────────────────

/// اطلاعات — local notification records (in-app inbox).
/// Mirrors public.notifications (017); `id` is the client-generated UUID
/// that the send-notification Edge Function upserts on (idempotent fan-out).
@DataClassName('LocalNotificationRow')
@TableIndex.sql('CREATE INDEX idx_notifications_inbox ON ')
@TableIndex.sql('CREATE INDEX idx_notifications_unread ON ')
class Notifications extends Table {
  TextColumn get id => text()();
  TextColumn get tenantId => text()();
  // NULL = tenant broadcast (visible to every member of the tenant).
  TextColumn get userId => text().nullable()();
  TextColumn get type => text()();
  TextColumn get title => text()();
  TextColumn get titleUrdu => text().nullable()();
  TextColumn get body => text().nullable()();
  TextColumn get bodyUrdu => text().nullable()();
  // JSON payload (deep links etc.), '{}' when empty.
  TextColumn get data => text().withDefault(const Constant('{}'))();
  // Origin/fan-out channel hint: 'in_app' | 'push' | 'email' (+ future).
  TextColumn get channel => text().withDefault(const Constant('in_app'))();
  IntColumn get readAt => integer().nullable()(); // epoch millis
  IntColumn get createdAt => integer()(); // epoch millis

  @override
  Set<Column> get primaryKey => {id};
}

/// اطلاع کی ترسیل کی قطار — per-channel dispatch outbox.
/// One row per (notification, channel). The dispatcher claims `pending`
/// rows whose backoff expired, calls the channel, and marks them
/// sent/failed/skipped. `sent` rows are pruned after 7 days.
@DataClassName('NotificationOutboxEntry')
@TableIndex.sql('CREATE INDEX idx_notification_outbox_due ON ')
@TableIndex.sql('CREATE INDEX idx_notification_outbox_notification ON ')
class NotificationOutbox extends Table {
  @override
  String get tableName => 'notification_outbox';

  TextColumn get id => text()();
  TextColumn get tenantId => text()();
  TextColumn get notificationId => text()();
  TextColumn get channel => text()();
  TextColumn get status => text().customConstraint(
        "NOT NULL DEFAULT 'pending' CHECK (\"status\" IN "
        "('pending', 'sending', 'sent', 'failed', 'skipped'))",
      )();
  IntColumn get attempts => integer().withDefault(const Constant(0))();
  IntColumn get nextRetryAt => integer().nullable()(); // epoch millis
  TextColumn get lastError => text().nullable()();
  IntColumn get createdAt => integer()(); // epoch millis

  @override
  Set<Column> get primaryKey => {id};
}

/// اطلاع کی ترجیحات — per-user per-channel opt-outs, cached locally.
/// Missing row = channel ENABLED (default-on), mirroring the server
/// table public.notification_preferences (017).
@DataClassName('LocalNotificationPreference')
class NotificationPreferences extends Table {
  @override
  String get tableName => 'notification_preferences';

  TextColumn get userId => text()();
  TextColumn get tenantId => text()();
  TextColumn get channel => text()();
  // 0/1 — matches the SyncConflicts.resolved convention in this file.
  IntColumn get enabled => integer().withDefault(const Constant(1))();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => {userId, tenantId, channel};
}
