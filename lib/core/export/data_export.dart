/// میرا ڈیٹا — Phase 15e data export (exit plan).
///
/// A madrasa can take its data out in open formats, offline, from
/// the local Drift database (the same source the reports read):
///
///   * XLSX bundle — one workbook, sheets: students, staff, dues,
///     fee collection, attendance summary, exam results (the
///     existing tabular pipeline, so numbers match the reports).
///   * CSV bundle — same tables stacked in one CSV (BOM for Excel).
///   * JSON full export — every local entity table for this
///     tenant, raw rows, with a manifest. Sync machinery and
///     caches are excluded and named in the manifest.
///
/// Honest scope: this exports what is ON THIS DEVICE. Server-only
/// modules (hifz, donations, salary, homework, timetable, hostel…)
/// live in Supabase and are not in the local DB; the UI says so.
/// The one-file .db backup (BackupService) remains the restore
/// path; these exports are for reading/migrating, not restore.
/// Google Drive auto-backup needs an owner-created OAuth client —
/// deferred as an owner decision, never faked.
library;

import 'dart:convert';

import 'package:drift/drift.dart';

import '../../data/local/app_database.dart';
import '../reports/data/report_data.dart';
import '../reports/export/csv_export.dart';
import '../reports/export/excel_export.dart';
import '../reports/export/tabular_data.dart';
import '../reports/report_branding.dart';
import '../reports/report_catalog.dart';
import '../reports/report_context.dart';
import '../reports/report_params.dart';
import '../reports/urdu_pdf.dart';

class DataExport {
  final AppDatabase db;
  final String tenantId;
  DataExport({required this.db, required this.tenantId});

  static const bundleReportIds = [
    'student_register',
    'teacher_register',
    'outstanding_fees',
    'fee_collection',
    'attendance_summary',
    'exam_results',
  ];

  /// Tables that are sync machinery / caches, not madrasa data.
  static const excludedTables = {
    'sync_queue',
    'sync_conflicts',
    'sync_states',
    'pending_uploads',
    'tenant_settings_cache',
    'academic_calendar_cache',
    'notification_outbox',
    '_backup_manifest',
  };

  Future<ReportContext> _ctx() async {
    final branding = await loadReportBranding(db, tenantId);
    return ReportContext(
      data: ReportData(db),
      branding: branding,
      urdu: UrduPdf(),
      params: ReportParams(tenantId: tenantId),
      definition: ReportCatalog.byId('student_register'),
    );
  }

  Future<List<ReportTable>> bundleTables() async {
    final ctx = await _ctx();
    final tables = <ReportTable>[];
    for (final id in bundleReportIds) {
      final built = await TabularData.build(id, ctx);
      if (built != null) tables.addAll(built);
    }
    return tables;
  }

  Future<Uint8List> xlsxBundle() async {
    final ctx = await _ctx();
    final tables = <ReportTable>[];
    for (final id in bundleReportIds) {
      final built = await TabularData.build(id, ctx);
      if (built != null) tables.addAll(built);
    }
    return Uint8List.fromList(
        ExcelExport.build(tables, branding: ctx.branding));
  }

  Future<String> csvBundle() async => CsvExport.build(await bundleTables());

  /// Full JSON export of local entity tables for this tenant.
  Future<String> jsonExport() async {
    final tableRows = await db
        .customSelect(
          "SELECT name FROM sqlite_master WHERE type='table' "
          "AND name NOT LIKE 'sqlite_%' ORDER BY name",
        )
        .get();
    final tables = <String, List<Map<String, dynamic>>>{};
    final skipped = <String>[];
    for (final t in tableRows) {
      final name = '${t.data['name']}';
      if (excludedTables.contains(name)) {
        skipped.add(name);
        continue;
      }
      final cols = await db.customSelect('PRAGMA table_info("$name")').get();
      final hasTenant = cols.any((c) => '${c.data['name']}' == 'tenant_id');
      final rows = hasTenant
          ? await db.customSelect(
              'SELECT * FROM "$name" WHERE tenant_id = ?',
              variables: [Variable.withString(tenantId)],
            ).get()
          : await db.customSelect('SELECT * FROM "$name"').get();
      tables[name] = [for (final r in rows) r.data];
    }
    return const JsonEncoder.withIndent('  ').convert({
      'manifest': {
        'app': 'Madrassa360',
        'tenant_id': tenantId,
        'exported_at': DateTime.now().toUtc().toIso8601String(),
        'scope': 'local device database only; server-only modules not included',
        'excluded_tables': skipped,
        'row_counts': {for (final e in tables.entries) e.key: e.value.length},
      },
      'tables': tables,
    });
  }
}
