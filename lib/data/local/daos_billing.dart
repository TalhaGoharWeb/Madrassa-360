part of 'app_database.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from app_database.dart; behaviour unchanged.

@DriftAccessor(tables: [Invoices])
class InvoicesDao extends DatabaseAccessor<AppDatabase>
    with _$InvoicesDaoMixin {
  InvoicesDao(super.db);

  Future<void> upsert(InvoicesCompanion entry) =>
      into(db.invoices).insertOnConflictUpdate(entry);

  Future<LocalInvoice?> getById(String id, String tenantId) =>
      (select(db.invoices)
            ..where((t) =>
                t.id.equals(id) &
                t.tenantId.equals(tenantId) &
                t.deletedAt.isNull()))
          .getSingleOrNull();

  Future<List<LocalInvoice>> listByTenant(String tenantId) =>
      (select(db.invoices)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .get();

  /// Hot offline query: a student's invoices, newest first.
  Future<List<LocalInvoice>> listByStudent(String tenantId, String studentId) =>
      (select(db.invoices)
            ..where((t) =>
                t.tenantId.equals(tenantId) &
                t.studentId.equals(studentId) &
                t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .get();

  Stream<List<LocalInvoice>> watchByTenant(String tenantId) =>
      (select(db.invoices)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .watch();

  Future<void> markClean(String id, String tenantId) => transaction(() async {
        final row = await (select(db.invoices)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .getSingleOrNull();
        if (row == null) return;
        await (update(db.invoices)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .write(InvoicesCompanion(serverRevision: Value(row.revision)));
      });
}

@DriftAccessor(tables: [Payments])
class PaymentsDao extends DatabaseAccessor<AppDatabase>
    with _$PaymentsDaoMixin {
  PaymentsDao(super.db);

  Future<void> upsert(PaymentsCompanion entry) =>
      into(db.payments).insertOnConflictUpdate(entry);

  Future<LocalPayment?> getById(String id, String tenantId) =>
      (select(db.payments)
            ..where((t) =>
                t.id.equals(id) &
                t.tenantId.equals(tenantId) &
                t.deletedAt.isNull()))
          .getSingleOrNull();

  Future<List<LocalPayment>> listByTenant(String tenantId) =>
      (select(db.payments)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .get();

  Stream<List<LocalPayment>> watchByTenant(String tenantId) =>
      (select(db.payments)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .watch();

  Future<void> markClean(String id, String tenantId) => transaction(() async {
        final row = await (select(db.payments)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .getSingleOrNull();
        if (row == null) return;
        await (update(db.payments)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .write(PaymentsCompanion(serverRevision: Value(row.revision)));
      });
}
