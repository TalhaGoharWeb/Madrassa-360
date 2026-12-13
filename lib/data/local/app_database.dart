/// مقامی ڈیٹا بیس (Drift + SQLite)
/// Local Drift database — the offline-first store for the Phase 5 sync engine.
///
/// Every business table carries `tenant_id` (multi-tenant scoping),
/// `revision` / `server_revision` (optimistic-concurrency bookkeeping),
/// `updated_at` / `deleted_at` (epoch millis; soft delete), and a `data`
/// JSON blob for flexible server columns, plus indexed key columns for the
/// queries the app actually runs offline.
///
/// There is deliberately NO `dirty` flag: the [SyncQueue] table is the
/// source of truth for pending pushes.
///
/// GENERATED CODE: run
///   flutter pub run build_runner build --delete-conflicting-outputs
/// to produce `app_database.g.dart` (see lib/data/local/BUILD_NOTES.md).
/// This file is hand-written and has NOT been compiled yet.

import 'package:drift/drift.dart';

part 'app_database.g.dart';
part 'tables_core.dart';
part 'tables_billing.dart';
part 'tables_academic.dart';
part 'tables_finance.dart';
part 'tables_sync.dart';
part 'tables_notifications.dart';
part 'daos_core.dart';
part 'daos_notifications.dart';

// ─────────────────────────────────────────────
// The database itself
// ─────────────────────────────────────────────

@DriftDatabase(
  tables: [
    Students,
    Classes,
    Darjas,
    AttendanceRecords,
    Invoices,
    Payments,
    Exams,
    Results,
    Announcements,
    Staffs,
    DarjaSections,
    LibraryBooks,
    BookIssues,
    Accounts,
    Transactions,
    IncomeEntries,
    ExpenseEntries,
    InvoiceItems,
    PendingUploads,
    TenantSettingsCache,
    AcademicCalendarCache,
    SyncQueue,
    SyncConflicts,
    SyncStates,
    Notifications,
    NotificationOutbox,
    NotificationPreferences,
  ],
  // Wave 5D (REG-P2-053): only the DAOs with callers survive — the 3
  // notification DAOs (live in lib/core/notifications/) and StudentsDao
  // (test-only: the local-DB fixture API in
  // test/integration/local_tenant_isolation_test.dart). The other 23
  // hand-written DAOs had zero callers; repositories and the sync engine
  // use Drift table accessors / raw SQL instead.
  daos: [
    StudentsDao,
    NotificationsDao,
    NotificationOutboxDao,
    NotificationPreferencesDao,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e);

  /// Single source for the schema version: database_provider.dart reads
  /// it BEFORE opening the file (pre-migration backup + downgrade guard,
  /// Wave C), so it must not drift from [schemaVersion].
  static const int currentSchemaVersion = 4;

  @override
  int get schemaVersion => currentSchemaVersion;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) async => m.createAll(),
        // v1 → v2: Phase 6 notifications tables. Fresh installs get them
        // via onCreate; existing v1 installs create just the new tables.
        // v2 → v3 (Wave 5D, REG-P2-053 / REG-P3-050): drop the dead local
        // Refunds / Discounts / Scholarships tables — no code reads them
        // (the sync engine knows them only as server-side string names in
        // sync_types.dart, which is untouched). Fresh installs never
        // create them.
        // v3 → v4 (Phase 13c): attendance_records.timing_id (register
        // dimension; existing rows keep NULL = default register) +
        // academic_calendar_cache for offline calendar config.
        onUpgrade: (m, from, to) async {
          if (from < 2) {
            await m.createTable(notifications);
            await m.createTable(notificationOutbox);
            await m.createTable(notificationPreferences);
          }
          if (from < 3) {
            await m.deleteTable('refunds');
            await m.deleteTable('discounts');
            await m.deleteTable('scholarships');
          }
          if (from < 4) {
            await m.addColumn(attendanceRecords, attendanceRecords.timingId);
            await m.createTable(academicCalendarCache);
          }
        },
        // Wave C downgrade guard (second line of defence — the file-level
        // check in database_provider.dart fires first): an older app
        // opening a NEWER database must fail honestly instead of running
        // onUpgrade backwards / misreading tables it does not know.
        // Nothing is modified before this throws.
        beforeOpen: (details) async {
          if (details.versionBefore != null &&
              details.versionBefore! > currentSchemaVersion) {
            throw StateError(
              'Local database schema v${details.versionBefore} is newer '
              'than this app supports (v$currentSchemaVersion). '
              'Update the app — your data has not been changed.',
            );
          }
        },
      );
}
