part of 'app_database.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from app_database.dart; behaviour unchanged.

/// زیر التواء اپ لوڈز — files queued for Supabase Storage.
/// A sync_queue row may reference a pending upload through the
/// `_pending_upload_id` payload key; the sync engine must not push that
/// row until the upload is done (see `_ensureUploadDone`).
@DataClassName('LocalPendingUpload')
@TableIndex.sql('CREATE INDEX idx_pending_uploads_status ON ')
class PendingUploads extends Table {
  @override
  String get tableName => 'pending_uploads';

  TextColumn get id => text()();
  TextColumn get tenantId => text()();
  // 'upload' | 'delete' — spelled out like SyncQueue's operation column.
  TextColumn get op => text().customConstraint(
        "NOT NULL CHECK (\"op\" IN ('upload', 'delete'))",
      )();
  TextColumn get localPath => text().nullable()(); // null for delete ops
  TextColumn get bucket => text()();
  TextColumn get destPath => text()();
  // 'pending' | 'uploading' | 'failed' | 'done'
  TextColumn get status => text().customConstraint(
        "NOT NULL DEFAULT 'pending' CHECK (\"status\" IN "
        "('pending', 'uploading', 'failed', 'done'))",
      )();
  IntColumn get retryCount => integer().withDefault(const Constant(0))();
  TextColumn get error => text().nullable()();
  IntColumn get createdAt => integer()(); // epoch millis

  @override
  Set<Column> get primaryKey => {id};
}

// ─────────────────────────────────────────────
// Sync-engine tables
// ─────────────────────────────────────────────

/// ٹیننٹ سیٹنگز کیش — per-tenant settings payload pulled from the server.
@DataClassName('LocalTenantSettings')
class TenantSettingsCache extends Table {
  @override
  String get tableName => 'tenant_settings_cache';

  TextColumn get tenantId => text()();
  TextColumn get payload => text()();
  IntColumn get cachedAt => integer()();

  @override
  Set<Column> get primaryKey => {tenantId};
}

/// تعلیمی کیلنڈر کیش — Phase 13c: per-tenant academic calendar
/// (timings + holidays + weekly-off/session) as one JSON payload, so
/// attendance marking keeps working offline with the real timings
/// instead of falling back to the legacy single register.
@DataClassName('LocalAcademicCalendar')
class AcademicCalendarCache extends Table {
  @override
  String get tableName => 'academic_calendar_cache';

  TextColumn get tenantId => text()();
  TextColumn get payload => text()();
  IntColumn get cachedAt => integer()();

  @override
  Set<Column> get primaryKey => {tenantId};
}

/// مطابقت پذیری کی قطار — the source of truth for pending pushes.
/// One row per local mutation that still has to reach the server.
@DataClassName('SyncQueueEntry')
@TableIndex.sql('CREATE INDEX idx_sync_queue_claim ON ')
@TableIndex.sql('CREATE INDEX idx_sync_queue_tenant ON ')
class SyncQueue extends Table {
  TextColumn get operationId => text()();
  TextColumn get tenantId => text()();
  TextColumn get entity => text()();
  TextColumn get entityId => text()();
  // customConstraint replaces drift's generated clause, so NOT NULL and the
  // DEFAULT are spelled out explicitly here.
  TextColumn get operation => text().customConstraint(
        "NOT NULL CHECK (\"operation\" IN ('create', 'update', 'delete'))",
      )();
  TextColumn get payloadJson => text()();
  IntColumn get baseRevision => integer().withDefault(const Constant(0))();
  IntColumn get createdAt => integer()();
  TextColumn get syncStatus => text().customConstraint(
        "NOT NULL DEFAULT 'pending' CHECK (\"sync_status\" IN "
        "('pending', 'in_progress', 'failed', 'done', 'dead_letter'))",
      )();
  IntColumn get retryCount => integer().withDefault(const Constant(0))();
  TextColumn get lastError => text().nullable()();
  IntColumn get nextRetryAt => integer().nullable()();

  @override
  Set<Column> get primaryKey => {operationId};
}

/// تنازعات — conflicts needing manual review (financial entities especially).
@DataClassName('SyncConflictEntry')
@TableIndex.sql('CREATE INDEX idx_sync_conflicts_open ON ')
class SyncConflicts extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get tenantId => text()();
  TextColumn get entity => text()();
  TextColumn get entityId => text()();
  TextColumn get localPayloadJson => text()();
  TextColumn get serverPayloadJson => text()();
  IntColumn get serverRevision => integer().nullable()();
  IntColumn get createdAt => integer()();
  IntColumn get resolved => integer().withDefault(const Constant(0))();
}

/// پل واٹرمارکس — per-entity, per-tenant pull watermarks.
@DataClassName('SyncStateEntry')
class SyncStates extends Table {
  @override
  String get tableName => 'sync_state';

  TextColumn get entity => text()();
  TextColumn get tenantId => text()();
  IntColumn get lastServerVersion => integer().withDefault(const Constant(0))();
  IntColumn get lastPullAt => integer().nullable()();

  @override
  Set<Column> get primaryKey => {entity, tenantId};
}
