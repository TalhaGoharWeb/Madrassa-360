part of 'app_database.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from app_database.dart; behaviour unchanged.

@DriftAccessor(tables: [Accounts])
class AccountsDao extends DatabaseAccessor<AppDatabase>
    with _$AccountsDaoMixin {
  AccountsDao(super.db);

  Future<void> upsert(AccountsCompanion entry) =>
      into(db.accounts).insertOnConflictUpdate(entry);

  Future<LocalAccount?> getById(String id, String tenantId) =>
      (select(db.accounts)
            ..where((t) =>
                t.id.equals(id) &
                t.tenantId.equals(tenantId) &
                t.deletedAt.isNull()))
          .getSingleOrNull();

  Future<List<LocalAccount>> listByTenant(String tenantId) =>
      (select(db.accounts)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .get();

  Stream<List<LocalAccount>> watchByTenant(String tenantId) =>
      (select(db.accounts)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .watch();

  Future<void> markClean(String id, String tenantId) => transaction(() async {
        final row = await (select(db.accounts)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .getSingleOrNull();
        if (row == null) return;
        await (update(db.accounts)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .write(AccountsCompanion(serverRevision: Value(row.revision)));
      });
}

@DriftAccessor(tables: [Transactions])
class TransactionsDao extends DatabaseAccessor<AppDatabase>
    with _$TransactionsDaoMixin {
  TransactionsDao(super.db);

  Future<void> upsert(TransactionsCompanion entry) =>
      into(db.transactions).insertOnConflictUpdate(entry);

  Future<LocalTransaction?> getById(String id, String tenantId) =>
      (select(db.transactions)
            ..where((t) =>
                t.id.equals(id) &
                t.tenantId.equals(tenantId) &
                t.deletedAt.isNull()))
          .getSingleOrNull();

  Future<List<LocalTransaction>> listByTenant(String tenantId) =>
      (select(db.transactions)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .get();

  Stream<List<LocalTransaction>> watchByTenant(String tenantId) =>
      (select(db.transactions)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .watch();

  Future<void> markClean(String id, String tenantId) => transaction(() async {
        final row = await (select(db.transactions)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .getSingleOrNull();
        if (row == null) return;
        await (update(db.transactions)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .write(TransactionsCompanion(serverRevision: Value(row.revision)));
      });
}

@DriftAccessor(tables: [IncomeEntries])
class IncomeEntriesDao extends DatabaseAccessor<AppDatabase>
    with _$IncomeEntriesDaoMixin {
  IncomeEntriesDao(super.db);

  Future<void> upsert(IncomeEntriesCompanion entry) =>
      into(db.incomeEntries).insertOnConflictUpdate(entry);

  Future<LocalIncome?> getById(String id, String tenantId) =>
      (select(db.incomeEntries)
            ..where((t) =>
                t.id.equals(id) &
                t.tenantId.equals(tenantId) &
                t.deletedAt.isNull()))
          .getSingleOrNull();

  Future<List<LocalIncome>> listByTenant(String tenantId) =>
      (select(db.incomeEntries)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .get();

  Stream<List<LocalIncome>> watchByTenant(String tenantId) =>
      (select(db.incomeEntries)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .watch();

  Future<void> markClean(String id, String tenantId) => transaction(() async {
        final row = await (select(db.incomeEntries)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .getSingleOrNull();
        if (row == null) return;
        await (update(db.incomeEntries)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .write(IncomeEntriesCompanion(serverRevision: Value(row.revision)));
      });
}

@DriftAccessor(tables: [ExpenseEntries])
class ExpenseEntriesDao extends DatabaseAccessor<AppDatabase>
    with _$ExpenseEntriesDaoMixin {
  ExpenseEntriesDao(super.db);

  Future<void> upsert(ExpenseEntriesCompanion entry) =>
      into(db.expenseEntries).insertOnConflictUpdate(entry);

  Future<LocalExpense?> getById(String id, String tenantId) =>
      (select(db.expenseEntries)
            ..where((t) =>
                t.id.equals(id) &
                t.tenantId.equals(tenantId) &
                t.deletedAt.isNull()))
          .getSingleOrNull();

  Future<List<LocalExpense>> listByTenant(String tenantId) =>
      (select(db.expenseEntries)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .get();

  Stream<List<LocalExpense>> watchByTenant(String tenantId) =>
      (select(db.expenseEntries)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .watch();

  Future<void> markClean(String id, String tenantId) => transaction(() async {
        final row = await (select(db.expenseEntries)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .getSingleOrNull();
        if (row == null) return;
        await (update(db.expenseEntries)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .write(
                ExpenseEntriesCompanion(serverRevision: Value(row.revision)));
      });
}

@DriftAccessor(tables: [Refunds])
class RefundsDao extends DatabaseAccessor<AppDatabase> with _$RefundsDaoMixin {
  RefundsDao(super.db);

  Future<void> upsert(RefundsCompanion entry) =>
      into(db.refunds).insertOnConflictUpdate(entry);

  Future<LocalRefund?> getById(String id, String tenantId) =>
      (select(db.refunds)
            ..where((t) =>
                t.id.equals(id) &
                t.tenantId.equals(tenantId) &
                t.deletedAt.isNull()))
          .getSingleOrNull();

  Future<List<LocalRefund>> listByTenant(String tenantId) => (select(db.refunds)
        ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
        ..orderBy([
          (t) => OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
        ]))
      .get();

  Stream<List<LocalRefund>> watchByTenant(String tenantId) =>
      (select(db.refunds)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .watch();

  Future<void> markClean(String id, String tenantId) => transaction(() async {
        final row = await (select(db.refunds)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .getSingleOrNull();
        if (row == null) return;
        await (update(db.refunds)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .write(RefundsCompanion(serverRevision: Value(row.revision)));
      });
}

@DriftAccessor(tables: [Discounts])
class DiscountsDao extends DatabaseAccessor<AppDatabase>
    with _$DiscountsDaoMixin {
  DiscountsDao(super.db);

  Future<void> upsert(DiscountsCompanion entry) =>
      into(db.discounts).insertOnConflictUpdate(entry);

  Future<LocalDiscount?> getById(String id, String tenantId) =>
      (select(db.discounts)
            ..where((t) =>
                t.id.equals(id) &
                t.tenantId.equals(tenantId) &
                t.deletedAt.isNull()))
          .getSingleOrNull();

  Future<List<LocalDiscount>> listByTenant(String tenantId) =>
      (select(db.discounts)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .get();

  Stream<List<LocalDiscount>> watchByTenant(String tenantId) =>
      (select(db.discounts)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .watch();

  Future<void> markClean(String id, String tenantId) => transaction(() async {
        final row = await (select(db.discounts)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .getSingleOrNull();
        if (row == null) return;
        await (update(db.discounts)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .write(DiscountsCompanion(serverRevision: Value(row.revision)));
      });
}

@DriftAccessor(tables: [Scholarships])
class ScholarshipsDao extends DatabaseAccessor<AppDatabase>
    with _$ScholarshipsDaoMixin {
  ScholarshipsDao(super.db);

  Future<void> upsert(ScholarshipsCompanion entry) =>
      into(db.scholarships).insertOnConflictUpdate(entry);

  Future<LocalScholarship?> getById(String id, String tenantId) =>
      (select(db.scholarships)
            ..where((t) =>
                t.id.equals(id) &
                t.tenantId.equals(tenantId) &
                t.deletedAt.isNull()))
          .getSingleOrNull();

  Future<List<LocalScholarship>> listByTenant(String tenantId) =>
      (select(db.scholarships)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .get();

  Stream<List<LocalScholarship>> watchByTenant(String tenantId) =>
      (select(db.scholarships)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .watch();

  Future<void> markClean(String id, String tenantId) => transaction(() async {
        final row = await (select(db.scholarships)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .getSingleOrNull();
        if (row == null) return;
        await (update(db.scholarships)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .write(ScholarshipsCompanion(serverRevision: Value(row.revision)));
      });
}

@DriftAccessor(tables: [InvoiceItems])
class InvoiceItemsDao extends DatabaseAccessor<AppDatabase>
    with _$InvoiceItemsDaoMixin {
  InvoiceItemsDao(super.db);

  Future<void> upsert(InvoiceItemsCompanion entry) =>
      into(db.invoiceItems).insertOnConflictUpdate(entry);

  Future<LocalInvoiceItem?> getById(String id, String tenantId) =>
      (select(db.invoiceItems)
            ..where((t) =>
                t.id.equals(id) &
                t.tenantId.equals(tenantId) &
                t.deletedAt.isNull()))
          .getSingleOrNull();

  Future<List<LocalInvoiceItem>> listByTenant(String tenantId) =>
      (select(db.invoiceItems)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .get();

  Stream<List<LocalInvoiceItem>> watchByTenant(String tenantId) =>
      (select(db.invoiceItems)
            ..where((t) => t.tenantId.equals(tenantId) & t.deletedAt.isNull())
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc)
            ]))
          .watch();

  Future<void> markClean(String id, String tenantId) => transaction(() async {
        final row = await (select(db.invoiceItems)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .getSingleOrNull();
        if (row == null) return;
        await (update(db.invoiceItems)
              ..where((t) => t.id.equals(id) & t.tenantId.equals(tenantId)))
            .write(InvoiceItemsCompanion(serverRevision: Value(row.revision)));
      });
}
