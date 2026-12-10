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
part 'daos_billing.dart';
part 'daos_academic.dart';
part 'daos_finance.dart';
part 'daos_sync.dart';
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
    Refunds,
    Discounts,
    Scholarships,
    InvoiceItems,
    PendingUploads,
    TenantSettingsCache,
    SyncQueue,
    SyncConflicts,
    SyncStates,
    Notifications,
    NotificationOutbox,
    NotificationPreferences,
  ],
  daos: [
    StudentsDao,
    ClassesDao,
    DarjasDao,
    AttendanceRecordsDao,
    InvoicesDao,
    PaymentsDao,
    ExamsDao,
    ResultsDao,
    AnnouncementsDao,
    StaffsDao,
    DarjaSectionsDao,
    LibraryBooksDao,
    BookIssuesDao,
    AccountsDao,
    TransactionsDao,
    IncomeEntriesDao,
    ExpenseEntriesDao,
    RefundsDao,
    DiscountsDao,
    ScholarshipsDao,
    InvoiceItemsDao,
    PendingUploadsDao,
    TenantSettingsDao,
    SyncQueueDao,
    SyncStateDao,
    SyncConflictDao,
    NotificationsDao,
    NotificationOutboxDao,
    NotificationPreferencesDao,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e);

  @override
  int get schemaVersion => 2;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) async => m.createAll(),
        // v1 → v2: Phase 6 notifications tables. Fresh installs get them
        // via onCreate; existing v1 installs create just the new tables.
        onUpgrade: (m, from, to) async {
          if (from < 2) {
            await m.createTable(notifications);
            await m.createTable(notificationOutbox);
            await m.createTable(notificationPreferences);
          }
        },
      );
}
