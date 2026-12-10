part of 'app_database.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from app_database.dart; behaviour unchanged.

/// امتحانات — cached exams.
@DataClassName('LocalExam')
@TableIndex.sql('CREATE INDEX idx_exams_tenant ON exams (tenant_id)')
@TableIndex.sql('CREATE INDEX idx_exams_class ON exams (tenant_id, class_id)')
class Exams extends Table {
  TextColumn get id => text()();
  TextColumn get tenantId => text()();
  TextColumn get name => text()();
  TextColumn get classId => text().nullable()();
  IntColumn get revision => integer().withDefault(const Constant(1))();
  IntColumn get serverRevision => integer().nullable()();
  IntColumn get updatedAt => integer()();
  IntColumn get deletedAt => integer().nullable()();
  TextColumn get data => text().withDefault(const Constant('{}'))();

  @override
  Set<Column> get primaryKey => {id};
}

/// نتائج — cached exam results.
@DataClassName('LocalResult')
@TableIndex.sql('CREATE INDEX idx_results_exam ON results (tenant_id, exam_id)')
@TableIndex
    .sql('CREATE INDEX idx_results_student ON results (tenant_id, student_id)')
class Results extends Table {
  TextColumn get id => text()();
  TextColumn get tenantId => text()();
  TextColumn get examId => text()();
  TextColumn get studentId => text()();
  RealColumn get marks => real().nullable()();
  IntColumn get revision => integer().withDefault(const Constant(1))();
  IntColumn get serverRevision => integer().nullable()();
  IntColumn get updatedAt => integer()();
  IntColumn get deletedAt => integer().nullable()();
  TextColumn get data => text().withDefault(const Constant('{}'))();

  @override
  Set<Column> get primaryKey => {id};
}

/// اعلانات — cached announcements.
@DataClassName('LocalAnnouncement')
@TableIndex
    .sql('CREATE INDEX idx_announcements_tenant ON announcements (tenant_id)')
class Announcements extends Table {
  TextColumn get id => text()();
  TextColumn get tenantId => text()();
  TextColumn get title => text()();
  TextColumn get audience => text().nullable()();
  IntColumn get revision => integer().withDefault(const Constant(1))();
  IntColumn get serverRevision => integer().nullable()();
  IntColumn get updatedAt => integer()();
  IntColumn get deletedAt => integer().nullable()();
  TextColumn get data => text().withDefault(const Constant('{}'))();

  @override
  Set<Column> get primaryKey => {id};
}

/// عملہ — staff directory.
@DataClassName('LocalStaff')
@TableIndex.sql('CREATE INDEX idx_staff_tenant ON staff (tenant_id)')
@TableIndex.sql('CREATE INDEX idx_staff_name ON staff (tenant_id, name)')
class Staffs extends Table {
  @override
  String get tableName => 'staff';

  TextColumn get id => text()();
  TextColumn get tenantId => text()();
  TextColumn get name => text()();
  TextColumn get designation => text().nullable()();
  IntColumn get revision => integer().withDefault(const Constant(1))();
  IntColumn get serverRevision => integer().nullable()();
  IntColumn get updatedAt => integer()();
  IntColumn get deletedAt => integer().nullable()();
  TextColumn get data => text().withDefault(const Constant('{}'))();

  @override
  Set<Column> get primaryKey => {id};
}

/// درجے کے حصے — sections within a darja.
@DataClassName('LocalDarjaSection')
@TableIndex
    .sql('CREATE INDEX idx_darja_sections_tenant ON darja_sections (tenant_id)')
@TableIndex.sql(
    'CREATE INDEX idx_darja_sections_darja ON darja_sections (tenant_id, darja_id)')
class DarjaSections extends Table {
  @override
  String get tableName => 'darja_sections';

  TextColumn get id => text()();
  TextColumn get tenantId => text()();
  TextColumn get darjaId => text()();
  IntColumn get revision => integer().withDefault(const Constant(1))();
  IntColumn get serverRevision => integer().nullable()();
  IntColumn get updatedAt => integer()();
  IntColumn get deletedAt => integer().nullable()();
  TextColumn get data => text().withDefault(const Constant('{}'))();

  @override
  Set<Column> get primaryKey => {id};
}

/// لائبریری کی کتابیں — library catalog.
@DataClassName('LocalLibraryBook')
@TableIndex
    .sql('CREATE INDEX idx_library_books_tenant ON library_books (tenant_id)')
@TableIndex.sql(
    'CREATE INDEX idx_library_books_title ON library_books (tenant_id, title)')
class LibraryBooks extends Table {
  @override
  String get tableName => 'library_books';

  TextColumn get id => text()();
  TextColumn get tenantId => text()();
  TextColumn get title => text()();
  IntColumn get revision => integer().withDefault(const Constant(1))();
  IntColumn get serverRevision => integer().nullable()();
  IntColumn get updatedAt => integer()();
  IntColumn get deletedAt => integer().nullable()();
  TextColumn get data => text().withDefault(const Constant('{}'))();

  @override
  Set<Column> get primaryKey => {id};
}

/// کتابوں کا اجرا — book lending records.
@DataClassName('LocalBookIssue')
@TableIndex
    .sql('CREATE INDEX idx_book_issues_tenant ON book_issues (tenant_id)')
@TableIndex.sql(
    'CREATE INDEX idx_book_issues_book ON book_issues (tenant_id, book_id)')
class BookIssues extends Table {
  @override
  String get tableName => 'book_issues';

  TextColumn get id => text()();
  TextColumn get tenantId => text()();
  TextColumn get bookId => text()();
  IntColumn get revision => integer().withDefault(const Constant(1))();
  IntColumn get serverRevision => integer().nullable()();
  IntColumn get updatedAt => integer()();
  IntColumn get deletedAt => integer().nullable()();
  TextColumn get data => text().withDefault(const Constant('{}'))();

  @override
  Set<Column> get primaryKey => {id};
}
