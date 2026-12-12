part of 'app_database.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from app_database.dart; behaviour unchanged.

// ─────────────────────────────────────────────
// Business tables (mirror of the server schema)
// ─────────────────────────────────────────────

/// طلبہ — cached students for offline use.
@DataClassName('LocalStudent')
@TableIndex.sql('CREATE INDEX idx_students_tenant ON students (tenant_id)')
@TableIndex
    .sql('CREATE INDEX idx_students_class ON students (tenant_id, class_id)')
@TableIndex
    .sql('CREATE INDEX idx_students_roll ON students (tenant_id, roll_no)')
class Students extends Table {
  TextColumn get id => text()();
  TextColumn get tenantId => text()();
  TextColumn get name => text()();
  TextColumn get rollNo => text().nullable()();
  TextColumn get classId => text().nullable()();
  IntColumn get revision => integer().withDefault(const Constant(1))();
  IntColumn get serverRevision => integer().nullable()();
  IntColumn get updatedAt => integer()();
  IntColumn get deletedAt => integer().nullable()();
  TextColumn get data => text().withDefault(const Constant('{}'))();

  @override
  Set<Column> get primaryKey => {id};
}

/// جماعتیں — cached classes.
@DataClassName('LocalClass')
@TableIndex.sql('CREATE INDEX idx_classes_tenant ON classes (tenant_id)')
@TableIndex
    .sql('CREATE INDEX idx_classes_darja ON classes (tenant_id, darja_id)')
class Classes extends Table {
  TextColumn get id => text()();
  TextColumn get tenantId => text()();
  TextColumn get name => text()();
  TextColumn get darjaId => text().nullable()();
  IntColumn get revision => integer().withDefault(const Constant(1))();
  IntColumn get serverRevision => integer().nullable()();
  IntColumn get updatedAt => integer()();
  IntColumn get deletedAt => integer().nullable()();
  TextColumn get data => text().withDefault(const Constant('{}'))();

  @override
  Set<Column> get primaryKey => {id};
}

/// درجات — cached darjas (grade levels).
@DataClassName('LocalDarja')
@TableIndex.sql('CREATE INDEX idx_darjas_tenant ON darjas (tenant_id)')
class Darjas extends Table {
  TextColumn get id => text()();
  TextColumn get tenantId => text()();
  TextColumn get name => text()();
  IntColumn get revision => integer().withDefault(const Constant(1))();
  IntColumn get serverRevision => integer().nullable()();
  IntColumn get updatedAt => integer()();
  IntColumn get deletedAt => integer().nullable()();
  TextColumn get data => text().withDefault(const Constant('{}'))();

  @override
  Set<Column> get primaryKey => {id};
}

/// حاضری — cached attendance records.
@DataClassName('LocalAttendanceRecord')
@TableIndex.sql('CREATE INDEX idx_attendance_lookup ON ')
@TableIndex.sql('CREATE INDEX idx_attendance_student ON ')
class AttendanceRecords extends Table {
  TextColumn get id => text()();
  TextColumn get tenantId => text()();
  TextColumn get studentId => text()();
  TextColumn get classId => text().nullable()();
  TextColumn get date => text()(); // YYYY-MM-DD
  // Phase 13c register dimension (attendance_timings.id). Nullable:
  // rows written before schema v4 / by the offline fallback carry
  // null = the tenant default register.
  TextColumn get timingId => text().nullable()();
  TextColumn get status => text()();
  IntColumn get revision => integer().withDefault(const Constant(1))();
  IntColumn get serverRevision => integer().nullable()();
  IntColumn get updatedAt => integer()();
  IntColumn get deletedAt => integer().nullable()();
  TextColumn get data => text().withDefault(const Constant('{}'))();

  @override
  Set<Column> get primaryKey => {id};
}
