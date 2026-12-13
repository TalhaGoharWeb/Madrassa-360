/// Wave C performance regressions (PERF-H4 + Mediums, deep audit
/// 2026-12-13):
///   * getAllResults — ONE query replaces the per-exam fan-out, with
///     the same publish gate, grouping and order.
///   * getDailyStatusCountsByClass — one query replaces one counts
///     call per class, identical numbers to per-class calls.
///   * Timeout coverage — license/finance/staff network calls fail
///     with TimeoutException instead of hanging forever.
///   * Family providers are autoDispose — an unlistened family
///     instance is dropped, not cached for the process lifetime.
library;

import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/data/local/app_database.dart' as adb;
import 'package:madrasa_360/data/models/attendance_record.dart';
import 'package:madrasa_360/data/models/attendance_status.dart';
import 'package:madrasa_360/data/models/result.dart';
import 'package:madrasa_360/data/repositories/attendance_repository.dart';
import 'package:madrasa_360/data/repositories/finance_repository.dart';
import 'package:madrasa_360/data/repositories/license_repository.dart';
import 'package:madrasa_360/data/repositories/result_repository.dart';
import 'package:madrasa_360/data/repositories/staff_repository.dart';
import 'package:madrasa_360/providers/result_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _tenant = 't1';

adb.AppDatabase _openDb() {
  final db = adb.AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  return db;
}

Exam _exam(String id, String date) => Exam(
      id: id,
      tenantId: _tenant,
      name: 'امتحان $id',
      examDate: date,
      totalMarks: 100,
    );

SubjectResult _result(String id, String examId, String studentId) =>
    SubjectResult(
      id: id,
      tenantId: _tenant,
      examId: examId,
      studentId: studentId,
      subject: 'Quran',
      marksObtained: 80,
      totalMarks: 100,
    );

void main() {
  group('getAllResults (PERF-H4 batched)', () {
    test('published+locked only, grouped, newest exam first', () async {
      final repo = LocalResultRepository(_openDb(), null);
      await repo.createExam(_exam('e-old', '2026-01-01'), tenantId: _tenant);
      await repo.createExam(_exam('e-new', '2026-09-01'), tenantId: _tenant);
      await repo.createExam(_exam('e-draft', '2026-12-01'), tenantId: _tenant);
      await repo.upsertResult(_result('r1', 'e-old', 's1'), tenantId: _tenant);
      await repo.upsertResult(_result('r2', 'e-new', 's1'), tenantId: _tenant);
      await repo.upsertResult(_result('r3', 'e-new', 's1'), tenantId: _tenant);
      await repo.upsertResult(_result('r4', 'e-new', 's2'), tenantId: _tenant);
      await repo.upsertResult(_result('r5', 'e-draft', 's1'),
          tenantId: _tenant);
      await repo.publishExam('e-old', tenantId: _tenant);
      await repo.publishExam('e-new', tenantId: _tenant);
      await repo.lockExam('e-old', tenantId: _tenant);
      // e-draft stays draft: its results must not appear.

      final all = await repo.getAllResults(tenantId: _tenant);
      expect(
        all.map((r) => '${r.examId}/${r.studentId}').toList(),
        ['e-new/s1', 'e-new/s2', 'e-old/s1'],
      );
      expect(all.first.subjects, hasLength(2));
      expect(all.first.examName, 'امتحان e-new');
      expect(all.first.examDate, '2026-09-01');

      // Equivalence with the old per-exam fan-out.
      final fanOut = <String>[];
      for (final exam in await repo.getExams(tenantId: _tenant)) {
        for (final r in await repo.getExamResults(exam.id, tenantId: _tenant)) {
          fanOut.add('${r.examId}/${r.studentId}');
        }
      }
      expect(all.map((r) => '${r.examId}/${r.studentId}').toList(), fanOut);
    });

    test('empty tenant returns empty', () async {
      final repo = LocalResultRepository(_openDb(), null);
      expect(await repo.getAllResults(tenantId: _tenant), isEmpty);
    });
  });

  group('getDailyStatusCountsByClass (PERF-H4 batched)', () {
    AttendanceRecord rec(String student, String classId,
            AttendanceStatus status, String timingKey) =>
        AttendanceRecord(
          tenantId: _tenant,
          studentId: student,
          studentName: student,
          studentRollNo: student,
          classId: classId,
          teacherId: 'teacher-1',
          date: '2026-12-10',
          status: status,
          timingId: timingKey == 'default' ? null : timingKey,
          timingKey: timingKey,
        );

    test('matches per-class getDailyStatusCounts exactly', () async {
      final repo = LocalAttendanceRepository(_openDb(), null);
      final date = DateTime(2026, 12, 10);
      await repo.saveAttendance([
        rec('s1', 'c1', AttendanceStatus.present, 'default'),
        rec('s2', 'c1', AttendanceStatus.absent, 'default'),
        rec('s3', 'c2', AttendanceStatus.leave, 'default'),
        rec('s4', 'c2', AttendanceStatus.present, 'default'),
      ]);
      // s2 absent in one register, present in another -> collapsed
      // present (collapseDailyStatus semantics), in c1 only.
      await repo.saveAttendance([
        rec('s2', 'c1', AttendanceStatus.present, 'timing-asr'),
      ]);

      final byClass = await repo.getDailyStatusCountsByClass(
        classIds: ['c1', 'c2', 'c-empty'],
        date: date,
        tenantId: _tenant,
      );
      for (final classId in ['c1', 'c2']) {
        final single = await repo.getDailyStatusCounts(
          classIds: [classId],
          date: date,
          tenantId: _tenant,
        );
        expect(byClass[classId], single, reason: classId);
      }
      expect(byClass.containsKey('c-empty'), isFalse);
      expect(byClass['c1'], (present: 2, absent: 0, leave: 0));
      expect(byClass['c2'], (present: 1, absent: 0, leave: 1));
    });

    test('empty class list returns empty map', () async {
      final repo = LocalAttendanceRepository(_openDb(), null);
      expect(
        await repo.getDailyStatusCountsByClass(
          classIds: const [],
          date: DateTime(2026, 12, 10),
          tenantId: _tenant,
        ),
        isEmpty,
      );
    });
  });

  group('timeout coverage (Medium)', () {
    late SupabaseClient hanging;
    SupabaseClient hangingClient() => SupabaseClient(
          'https://example.supabase.co',
          'anon-key',
          httpClient: _HangingHttpClient(),
        );

    testWidgets('license read times out instead of hanging', (tester) async {
      Object? error;
      LicenseRepository(hanging = hangingClient())
          .revokeLicense(const LicenseRecord(
        id: 'lic-1',
        tenantId: _tenant,
        planId: null,
        status: 'active',
        issuedAt: null,
        expiresAt: null,
        maxUsers: null,
        maxStudents: null,
        enabledModules: [],
        tenantName: null,
        tenantCode: null,
        planName: null,
      ))
          .then((_) {}, onError: (Object e) {
        error = e;
      });
      await tester.pump(const Duration(seconds: 21));
      expect(error, isA<LicenseOperationException>());
      hanging.auth.stopAutoRefresh();
    });

    testWidgets('finance getInvoice times out instead of hanging',
        (tester) async {
      Object? error;
      LocalFinanceRepository(_openDb(), null, client: hanging = hangingClient())
          .getInvoice('inv-1', tenantId: _tenant)
          .then((_) {}, onError: (Object e) {
        error = e;
      });
      await tester.pump(const Duration(seconds: 21));
      expect(error, isA<TimeoutException>());
      hanging.auth.stopAutoRefresh();
    });

    testWidgets('staff getStaffById times out instead of hanging',
        (tester) async {
      Object? error;
      LocalStaffRepository(_openDb(), null, client: hanging = hangingClient())
          .getStaffById('st-1', tenantId: _tenant)
          .then((_) {}, onError: (Object e) {
        error = e;
      });
      await tester.pump(const Duration(seconds: 21));
      expect(error, isA<TimeoutException>());
      hanging.auth.stopAutoRefresh();
    });
  });

  group('family autoDispose (rebuild/cache Medium)', () {
    test('unlistened examResults instance is dropped and refetched', () async {
      final fake = _CountingResultRepository();
      final container = ProviderContainer(overrides: [
        currentTenantIdProvider.overrideWithValue(_tenant),
        resultRepositoryProvider.overrideWithValue(fake),
      ]);
      addTearDown(container.dispose);

      final sub = container.listen(examResultsProvider('e1'), (_, __) {});
      await container.read(examResultsProvider('e1').future);
      expect(fake.examResultsCalls, 1);
      sub.close();
      // Let autoDispose run, then read again: a forever-cached
      // family would serve the stale value without a second call.
      await Future<void>.delayed(Duration.zero);
      await container.read(examResultsProvider('e1').future);
      expect(fake.examResultsCalls, 2);
    });
  });
}

/// HTTP client whose requests never complete — a stalled network.
class _HangingHttpClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      Completer<http.StreamedResponse>().future;
}

class _CountingResultRepository implements IResultRepository {
  int examResultsCalls = 0;

  @override
  Future<List<StudentResult>> getExamResults(String examId,
      {required String tenantId, bool includeUnpublished = false}) async {
    examResultsCalls++;
    return const [];
  }

  @override
  Future<List<StudentResult>> getAllResults({required String tenantId}) async =>
      const [];

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}
