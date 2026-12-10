part of 'app_database.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from app_database.dart; behaviour unchanged.

// ─────────────────────────────────────────────
// DAOs — one per business entity
// ─────────────────────────────────────────────

@DriftAccessor(tables: [Students])
class StudentsDao extends DatabaseAccessor<AppDatabase>
    with _$StudentsDaoMixin {
  StudentsDao(super.db);

  Future<void> upsert(StudentsCompanion entry) =>
      into(db.students).insertOnConflictUpdate(entry);

  Future<LocalStudent?> getById(String id, String tenantId) =>
      (select(db.students)
            ..where((t) =>
                t.id.equals(id) &
                t.tenantId.equals(tenantId) &
                t.deletedAt.isNull()))
          .getSingleOrNull();

  Future<List<LocalStudent>> listByTenant(String tenantId) =>
      (select(db.students)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .get();

  Stream<List<LocalStudent>> watchByTenant(String tenantId) =>
      (select(db.students)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .watch();

  /// server_revision := revision (local row now matches the server).
  /// Queue state is NOT touched here — [SyncQueueDao] owns it.
  Future<void> markClean(String id, String tenantId) => transaction(() async {
        final row = await (select(db.students)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .getSingleOrNull();
        if (row == null) return;
        await (update(db.students)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .write(StudentsCompanion(serverRevision: Value(row.revision)));
      });
}

@DriftAccessor(tables: [Classes])
class ClassesDao extends DatabaseAccessor<AppDatabase> with _$ClassesDaoMixin {
  ClassesDao(super.db);

  Future<void> upsert(ClassesCompanion entry) =>
      into(db.classes).insertOnConflictUpdate(entry);

  Future<LocalClass?> getById(String id, String tenantId) => (select(db.classes)
        ..where((t) =>
            t.id.equals(id) &
            t.tenantId.equals(tenantId) &
            t.deletedAt.isNull()))
      .getSingleOrNull();

  Future<List<LocalClass>> listByTenant(String tenantId) => (select(db.classes)
        ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
        ..orderBy([
          (t) => OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
        ]))
      .get();

  Stream<List<LocalClass>> watchByTenant(String tenantId) => (select(db.classes)
        ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
        ..orderBy([
          (t) => OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
        ]))
      .watch();

  Future<void> markClean(String id, String tenantId) => transaction(() async {
        final row = await (select(db.classes)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .getSingleOrNull();
        if (row == null) return;
        await (update(db.classes)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .write(ClassesCompanion(serverRevision: Value(row.revision)));
      });
}

@DriftAccessor(tables: [Darjas])
class DarjasDao extends DatabaseAccessor<AppDatabase> with _$DarjasDaoMixin {
  DarjasDao(super.db);

  Future<void> upsert(DarjasCompanion entry) =>
      into(db.darjas).insertOnConflictUpdate(entry);

  Future<LocalDarja?> getById(String id, String tenantId) => (select(db.darjas)
        ..where((t) =>
            t.id.equals(id) &
            t.tenantId.equals(tenantId) &
            t.deletedAt.isNull()))
      .getSingleOrNull();

  Future<List<LocalDarja>> listByTenant(String tenantId) => (select(db.darjas)
        ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
        ..orderBy([
          (t) => OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
        ]))
      .get();

  Stream<List<LocalDarja>> watchByTenant(String tenantId) => (select(db.darjas)
        ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
        ..orderBy([
          (t) => OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
        ]))
      .watch();

  Future<void> markClean(String id, String tenantId) => transaction(() async {
        final row = await (select(db.darjas)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .getSingleOrNull();
        if (row == null) return;
        await (update(db.darjas)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .write(DarjasCompanion(serverRevision: Value(row.revision)));
      });
}

@DriftAccessor(tables: [AttendanceRecords])
class AttendanceRecordsDao extends DatabaseAccessor<AppDatabase>
    with _$AttendanceRecordsDaoMixin {
  AttendanceRecordsDao(super.db);

  Future<void> upsert(AttendanceRecordsCompanion entry) =>
      into(db.attendanceRecords).insertOnConflictUpdate(entry);

  Future<LocalAttendanceRecord?> getById(String id, String tenantId) =>
      (select(db.attendanceRecords)
            ..where((t) =>
                t.id.equals(id) &
                t.tenantId.equals(tenantId) &
                t.deletedAt.isNull()))
          .getSingleOrNull();

  Future<List<LocalAttendanceRecord>> listByTenant(String tenantId) =>
      (select(db.attendanceRecords)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .get();

  /// Hot offline query: one class on one day.
  Future<List<LocalAttendanceRecord>> listByClassAndDate(
          String tenantId, String classId, String date) =>
      (select(db.attendanceRecords)
            ..where((t) =>
                t.tenantId.equals(tenantId) &
                t.classId.equals(classId) &
                t.date.equals(date) &
                t.deletedAt.isNull()))
          .get();

  Stream<List<LocalAttendanceRecord>> watchByTenant(String tenantId) =>
      (select(db.attendanceRecords)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .watch();

  Future<void> markClean(String id, String tenantId) => transaction(() async {
        final row = await (select(db.attendanceRecords)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .getSingleOrNull();
        if (row == null) return;
        await (update(db.attendanceRecords)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .write(AttendanceRecordsCompanion(
                serverRevision: Value(row.revision)));
      });
}
