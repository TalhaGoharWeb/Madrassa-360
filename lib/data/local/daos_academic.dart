part of 'app_database.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from app_database.dart; behaviour unchanged.

@DriftAccessor(tables: [Exams])
class ExamsDao extends DatabaseAccessor<AppDatabase> with _$ExamsDaoMixin {
  ExamsDao(super.db);

  Future<void> upsert(ExamsCompanion entry) =>
      into(db.exams).insertOnConflictUpdate(entry);

  Future<LocalExam?> getById(String id, String tenantId) => (select(db.exams)
        ..where((t) =>
            t.id.equals(id) &
            t.tenantId.equals(tenantId) &
            t.deletedAt.isNull()))
      .getSingleOrNull();

  Future<List<LocalExam>> listByTenant(String tenantId) => (select(db.exams)
        ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
        ..orderBy([
          (t) => OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
        ]))
      .get();

  Stream<List<LocalExam>> watchByTenant(String tenantId) => (select(db.exams)
        ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
        ..orderBy([
          (t) => OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
        ]))
      .watch();

  Future<void> markClean(String id, String tenantId) => transaction(() async {
        final row = await (select(db.exams)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .getSingleOrNull();
        if (row == null) return;
        await (update(db.exams)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .write(ExamsCompanion(serverRevision: Value(row.revision)));
      });
}

@DriftAccessor(tables: [Results])
class ResultsDao extends DatabaseAccessor<AppDatabase> with _$ResultsDaoMixin {
  ResultsDao(super.db);

  Future<void> upsert(ResultsCompanion entry) =>
      into(db.results).insertOnConflictUpdate(entry);

  Future<LocalResult?> getById(String id, String tenantId) =>
      (select(db.results)
            ..where((t) =>
                t.id.equals(id) &
                t.tenantId.equals(tenantId) &
                t.deletedAt.isNull()))
          .getSingleOrNull();

  Future<List<LocalResult>> listByTenant(String tenantId) => (select(db.results)
        ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
        ..orderBy([
          (t) => OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
        ]))
      .get();

  /// Hot offline query: all results for one exam.
  Future<List<LocalResult>> listByExam(String tenantId, String examId) =>
      (select(db.results)
            ..where((t) =>
                t.tenantId.equals(tenantId) &
                t.examId.equals(examId) &
                t.deletedAt.isNull()))
          .get();

  Stream<List<LocalResult>> watchByTenant(String tenantId) =>
      (select(db.results)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .watch();

  Future<void> markClean(String id, String tenantId) => transaction(() async {
        final row = await (select(db.results)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .getSingleOrNull();
        if (row == null) return;
        await (update(db.results)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .write(ResultsCompanion(serverRevision: Value(row.revision)));
      });
}

@DriftAccessor(tables: [Announcements])
class AnnouncementsDao extends DatabaseAccessor<AppDatabase>
    with _$AnnouncementsDaoMixin {
  AnnouncementsDao(super.db);

  Future<void> upsert(AnnouncementsCompanion entry) =>
      into(db.announcements).insertOnConflictUpdate(entry);

  Future<LocalAnnouncement?> getById(String id, String tenantId) =>
      (select(db.announcements)
            ..where((t) =>
                t.id.equals(id) &
                t.tenantId.equals(tenantId) &
                t.deletedAt.isNull()))
          .getSingleOrNull();

  Future<List<LocalAnnouncement>> listByTenant(String tenantId) =>
      (select(db.announcements)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .get();

  Stream<List<LocalAnnouncement>> watchByTenant(String tenantId) =>
      (select(db.announcements)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .watch();

  Future<void> markClean(String id, String tenantId) => transaction(() async {
        final row = await (select(db.announcements)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .getSingleOrNull();
        if (row == null) return;
        await (update(db.announcements)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .write(AnnouncementsCompanion(serverRevision: Value(row.revision)));
      });
}

@DriftAccessor(tables: [Staffs])
class StaffsDao extends DatabaseAccessor<AppDatabase> with _$StaffsDaoMixin {
  StaffsDao(super.db);

  Future<void> upsert(StaffsCompanion entry) =>
      into(db.staffs).insertOnConflictUpdate(entry);

  Future<LocalStaff?> getById(String id, String tenantId) => (select(db.staffs)
        ..where((t) =>
            t.id.equals(id) &
            t.tenantId.equals(tenantId) &
            t.deletedAt.isNull()))
      .getSingleOrNull();

  Future<List<LocalStaff>> listByTenant(String tenantId) => (select(db.staffs)
        ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
        ..orderBy([
          (t) => OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
        ]))
      .get();

  Stream<List<LocalStaff>> watchByTenant(String tenantId) => (select(db.staffs)
        ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
        ..orderBy([
          (t) => OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
        ]))
      .watch();

  Future<void> markClean(String id, String tenantId) => transaction(() async {
        final row = await (select(db.staffs)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .getSingleOrNull();
        if (row == null) return;
        await (update(db.staffs)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .write(StaffsCompanion(serverRevision: Value(row.revision)));
      });
}

@DriftAccessor(tables: [DarjaSections])
class DarjaSectionsDao extends DatabaseAccessor<AppDatabase>
    with _$DarjaSectionsDaoMixin {
  DarjaSectionsDao(super.db);

  Future<void> upsert(DarjaSectionsCompanion entry) =>
      into(db.darjaSections).insertOnConflictUpdate(entry);

  Future<LocalDarjaSection?> getById(String id, String tenantId) =>
      (select(db.darjaSections)
            ..where((t) =>
                t.id.equals(id) &
                t.tenantId.equals(tenantId) &
                t.deletedAt.isNull()))
          .getSingleOrNull();

  Future<List<LocalDarjaSection>> listByTenant(String tenantId) =>
      (select(db.darjaSections)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .get();

  Stream<List<LocalDarjaSection>> watchByTenant(String tenantId) =>
      (select(db.darjaSections)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .watch();

  Future<void> markClean(String id, String tenantId) => transaction(() async {
        final row = await (select(db.darjaSections)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .getSingleOrNull();
        if (row == null) return;
        await (update(db.darjaSections)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .write(DarjaSectionsCompanion(serverRevision: Value(row.revision)));
      });
}

@DriftAccessor(tables: [LibraryBooks])
class LibraryBooksDao extends DatabaseAccessor<AppDatabase>
    with _$LibraryBooksDaoMixin {
  LibraryBooksDao(super.db);

  Future<void> upsert(LibraryBooksCompanion entry) =>
      into(db.libraryBooks).insertOnConflictUpdate(entry);

  Future<LocalLibraryBook?> getById(String id, String tenantId) =>
      (select(db.libraryBooks)
            ..where((t) =>
                t.id.equals(id) &
                t.tenantId.equals(tenantId) &
                t.deletedAt.isNull()))
          .getSingleOrNull();

  Future<List<LocalLibraryBook>> listByTenant(String tenantId) =>
      (select(db.libraryBooks)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .get();

  Stream<List<LocalLibraryBook>> watchByTenant(String tenantId) =>
      (select(db.libraryBooks)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .watch();

  Future<void> markClean(String id, String tenantId) => transaction(() async {
        final row = await (select(db.libraryBooks)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .getSingleOrNull();
        if (row == null) return;
        await (update(db.libraryBooks)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .write(LibraryBooksCompanion(serverRevision: Value(row.revision)));
      });
}

@DriftAccessor(tables: [BookIssues])
class BookIssuesDao extends DatabaseAccessor<AppDatabase>
    with _$BookIssuesDaoMixin {
  BookIssuesDao(super.db);

  Future<void> upsert(BookIssuesCompanion entry) =>
      into(db.bookIssues).insertOnConflictUpdate(entry);

  Future<LocalBookIssue?> getById(String id, String tenantId) =>
      (select(db.bookIssues)
            ..where((t) =>
                t.id.equals(id) &
                t.tenantId.equals(tenantId) &
                t.deletedAt.isNull()))
          .getSingleOrNull();

  Future<List<LocalBookIssue>> listByTenant(String tenantId) =>
      (select(db.bookIssues)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .get();

  Stream<List<LocalBookIssue>> watchByTenant(String tenantId) =>
      (select(db.bookIssues)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .watch();

  Future<void> markClean(String id, String tenantId) => transaction(() async {
        final row = await (select(db.bookIssues)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .getSingleOrNull();
        if (row == null) return;
        await (update(db.bookIssues)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .write(BookIssuesCompanion(serverRevision: Value(row.revision)));
      });
}
