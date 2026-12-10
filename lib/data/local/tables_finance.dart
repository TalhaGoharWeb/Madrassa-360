part of 'app_database.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from app_database.dart; behaviour unchanged.

/// اکاؤنٹس — chart of accounts.
@DataClassName('LocalAccount')
@TableIndex.sql('CREATE INDEX idx_accounts_tenant ON accounts (tenant_id)')
@TableIndex.sql('CREATE INDEX idx_accounts_code ON accounts (tenant_id, code)')
class Accounts extends Table {
  @override
  String get tableName => 'accounts';

  TextColumn get id => text()();
  TextColumn get tenantId => text()();
  TextColumn get code => text()();
  IntColumn get revision => integer().withDefault(const Constant(1))();
  IntColumn get serverRevision => integer().nullable()();
  IntColumn get updatedAt => integer()();
  IntColumn get deletedAt => integer().nullable()();
  TextColumn get data => text().withDefault(const Constant('{}'))();

  @override
  Set<Column> get primaryKey => {id};
}

/// لین دین — journal transactions.
@DataClassName('LocalTransaction')
@TableIndex
    .sql('CREATE INDEX idx_transactions_tenant ON transactions (tenant_id)')
class Transactions extends Table {
  @override
  String get tableName => 'transactions';

  TextColumn get id => text()();
  TextColumn get tenantId => text()();
  IntColumn get revision => integer().withDefault(const Constant(1))();
  IntColumn get serverRevision => integer().nullable()();
  IntColumn get updatedAt => integer()();
  IntColumn get deletedAt => integer().nullable()();
  TextColumn get data => text().withDefault(const Constant('{}'))();

  @override
  Set<Column> get primaryKey => {id};
}

/// آمدنی — income entries.
@DataClassName('LocalIncome')
@TableIndex.sql('CREATE INDEX idx_income_tenant ON income (tenant_id)')
class IncomeEntries extends Table {
  @override
  String get tableName => 'income';

  TextColumn get id => text()();
  TextColumn get tenantId => text()();
  IntColumn get revision => integer().withDefault(const Constant(1))();
  IntColumn get serverRevision => integer().nullable()();
  IntColumn get updatedAt => integer()();
  IntColumn get deletedAt => integer().nullable()();
  TextColumn get data => text().withDefault(const Constant('{}'))();

  @override
  Set<Column> get primaryKey => {id};
}

/// اخراجات — expense entries.
@DataClassName('LocalExpense')
@TableIndex.sql('CREATE INDEX idx_expenses_tenant ON expenses (tenant_id)')
class ExpenseEntries extends Table {
  @override
  String get tableName => 'expenses';

  TextColumn get id => text()();
  TextColumn get tenantId => text()();
  IntColumn get revision => integer().withDefault(const Constant(1))();
  IntColumn get serverRevision => integer().nullable()();
  IntColumn get updatedAt => integer()();
  IntColumn get deletedAt => integer().nullable()();
  TextColumn get data => text().withDefault(const Constant('{}'))();

  @override
  Set<Column> get primaryKey => {id};
}

/// رقم کی واپسی — fee refunds.
@DataClassName('LocalRefund')
@TableIndex.sql('CREATE INDEX idx_refunds_tenant ON refunds (tenant_id)')
class Refunds extends Table {
  @override
  String get tableName => 'refunds';

  TextColumn get id => text()();
  TextColumn get tenantId => text()();
  IntColumn get revision => integer().withDefault(const Constant(1))();
  IntColumn get serverRevision => integer().nullable()();
  IntColumn get updatedAt => integer()();
  IntColumn get deletedAt => integer().nullable()();
  TextColumn get data => text().withDefault(const Constant('{}'))();

  @override
  Set<Column> get primaryKey => {id};
}

/// رعایتیں — invoice discounts.
@DataClassName('LocalDiscount')
@TableIndex.sql('CREATE INDEX idx_discounts_tenant ON discounts (tenant_id)')
@TableIndex.sql(
    'CREATE INDEX idx_discounts_invoice ON discounts (tenant_id, invoice_id)')
class Discounts extends Table {
  @override
  String get tableName => 'discounts';

  TextColumn get id => text()();
  TextColumn get tenantId => text()();
  TextColumn get invoiceId => text().nullable()();
  IntColumn get revision => integer().withDefault(const Constant(1))();
  IntColumn get serverRevision => integer().nullable()();
  IntColumn get updatedAt => integer()();
  IntColumn get deletedAt => integer().nullable()();
  TextColumn get data => text().withDefault(const Constant('{}'))();

  @override
  Set<Column> get primaryKey => {id};
}

/// وظائف — scholarships.
@DataClassName('LocalScholarship')
@TableIndex
    .sql('CREATE INDEX idx_scholarships_tenant ON scholarships (tenant_id)')
@TableIndex.sql(
    'CREATE INDEX idx_scholarships_student ON scholarships (tenant_id, student_id)')
class Scholarships extends Table {
  @override
  String get tableName => 'scholarships';

  TextColumn get id => text()();
  TextColumn get tenantId => text()();
  TextColumn get studentId => text().nullable()();
  IntColumn get revision => integer().withDefault(const Constant(1))();
  IntColumn get serverRevision => integer().nullable()();
  IntColumn get updatedAt => integer()();
  IntColumn get deletedAt => integer().nullable()();
  TextColumn get data => text().withDefault(const Constant('{}'))();

  @override
  Set<Column> get primaryKey => {id};
}

/// بل کی مدات — invoice line items.
@DataClassName('LocalInvoiceItem')
@TableIndex
    .sql('CREATE INDEX idx_invoice_items_tenant ON invoice_items (tenant_id)')
@TableIndex.sql(
    'CREATE INDEX idx_invoice_items_invoice ON invoice_items (tenant_id, invoice_id)')
class InvoiceItems extends Table {
  @override
  String get tableName => 'invoice_items';

  TextColumn get id => text()();
  TextColumn get tenantId => text()();
  TextColumn get invoiceId => text()();
  IntColumn get revision => integer().withDefault(const Constant(1))();
  IntColumn get serverRevision => integer().nullable()();
  IntColumn get updatedAt => integer()();
  IntColumn get deletedAt => integer().nullable()();
  TextColumn get data => text().withDefault(const Constant('{}'))();

  @override
  Set<Column> get primaryKey => {id};
}
