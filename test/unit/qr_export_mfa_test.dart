/// Phase 15e unit tests: student QR payload, data export bundle,
/// certificate serial shape (client-side expectations of 079).
library;

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/export/data_export.dart';
import 'package:madrasa_360/core/qr/student_qr.dart';
import 'package:madrasa_360/data/local/app_database.dart';

void main() {
  group('StudentQr', () {
    test('round-trip encode/parse', () {
      final raw = StudentQr.encode('tenant-1', 'student-9');
      final parsed = StudentQr.tryParse(raw);
      expect(parsed, isNotNull);
      expect(parsed!.tenantId, 'tenant-1');
      expect(parsed.studentId, 'student-9');
    });

    test('foreign QR rejected', () {
      expect(StudentQr.tryParse('https://example.com'), isNull);
      expect(StudentQr.tryParse(''), isNull);
      expect(StudentQr.tryParse('M360QR1|t|s'), isNull);
    });

    test('tampered student id rejected by checksum', () {
      final raw = StudentQr.encode('tenant-1', 'student-9');
      final tampered = raw.replaceFirst('student-9', 'student-8');
      expect(StudentQr.tryParse(tampered), isNull);
    });

    test('tampered checksum rejected', () {
      final raw = StudentQr.encode('tenant-1', 'student-9');
      final tampered = '${raw.substring(0, raw.length - 1)}0';
      // Only fails if last char was not already 0; force a flip.
      final flipped =
          raw.endsWith('0') ? '${raw.substring(0, raw.length - 1)}1' : tampered;
      expect(StudentQr.tryParse(flipped), isNull);
    });
  });

  group('DataExport', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    test('json export: manifest, tenant scope, exclusions named', () async {
      final export = DataExport(db: db, tenantId: 't1');
      final decoded =
          jsonDecode(await export.jsonExport()) as Map<String, dynamic>;
      final manifest = decoded['manifest'] as Map<String, dynamic>;
      expect(manifest['tenant_id'], 't1');
      expect(manifest['excluded_tables'], contains('sync_queue'));
      final tables = decoded['tables'] as Map<String, dynamic>;
      expect(tables.keys, contains('students'));
      expect(tables.keys, isNot(contains('sync_queue')));
      expect(manifest['row_counts'], isA<Map<dynamic, dynamic>>());
    });

    test('xlsx bundle produces a real workbook (PK zip magic)', () async {
      final export = DataExport(db: db, tenantId: 't1');
      final bytes = await export.xlsxBundle();
      expect(bytes.length, greaterThan(100));
      expect(bytes[0], 0x50); // P
      expect(bytes[1], 0x4B); // K
    });

    test('csv bundle has BOM and Urdu headers', () async {
      final export = DataExport(db: db, tenantId: 't1');
      final csv = await export.csvBundle();
      expect(csv.startsWith('\uFEFF'), isTrue);
      expect(csv, contains('نام'));
    });
  });

  group('certificate serial shape (079 contract)', () {
    test('regex accepts minted format, rejects legacy/free text', () {
      final re = RegExp(r'^M360-\d{4}-\d{6}-[0-9A-F]{4}$');
      expect(re.hasMatch('M360-2026-000123-AB12'), isTrue);
      expect(re.hasMatch('CERT-20261213-001'), isFalse);
      expect(re.hasMatch('M360-2026-123-AB12'), isFalse);
    });
  });
}
