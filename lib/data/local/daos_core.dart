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
  /// Queue state is NOT touched here — [SyncQueue] owns it.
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
