part of 'app_database.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from app_database.dart; behaviour unchanged.

/// فیس کے بل — cached fee invoices.
@DataClassName('LocalInvoice')
@TableIndex.sql(
    'CREATE INDEX idx_invoices_student ON invoices (tenant_id, student_id)')
@TableIndex
    .sql('CREATE INDEX idx_invoices_status ON invoices (tenant_id, status)')
class Invoices extends Table {
  TextColumn get id => text()();
  TextColumn get tenantId => text()();
  TextColumn get studentId => text()();
  TextColumn get status => text().withDefault(const Constant('unpaid'))();
  RealColumn get total => real().withDefault(const Constant(0.0))();
  IntColumn get revision => integer().withDefault(const Constant(1))();
  IntColumn get serverRevision => integer().nullable()();
  IntColumn get updatedAt => integer()();
  IntColumn get deletedAt => integer().nullable()();
  TextColumn get data => text().withDefault(const Constant('{}'))();

  @override
  Set<Column> get primaryKey => {id};
}

/// ادائیگیاں — cached payments.
@DataClassName('LocalPayment')
@TableIndex.sql(
    'CREATE INDEX idx_payments_student ON payments (tenant_id, student_id)')
@TableIndex.sql(
    'CREATE INDEX idx_payments_invoice ON payments (tenant_id, invoice_id)')
class Payments extends Table {
  TextColumn get id => text()();
  TextColumn get tenantId => text()();
  TextColumn get studentId => text().nullable()();
  TextColumn get invoiceId => text().nullable()();
  RealColumn get amount => real().withDefault(const Constant(0.0))();
  IntColumn get revision => integer().withDefault(const Constant(1))();
  IntColumn get serverRevision => integer().nullable()();
  IntColumn get updatedAt => integer()();
  IntColumn get deletedAt => integer().nullable()();
  TextColumn get data => text().withDefault(const Constant('{}'))();

  @override
  Set<Column> get primaryKey => {id};
}
