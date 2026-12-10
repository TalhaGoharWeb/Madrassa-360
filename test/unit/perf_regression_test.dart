/// Performance regression tests (REG-P3-064).
///
/// What is real here: Stopwatch-timed runs of the app's actual hot
/// paths against realistically large in-memory inputs. Thresholds are
/// deliberately GENEROUS (100x+ above the measured time on this
/// machine) — they exist to catch 10x regressions (an accidental O(n²),
/// a per-row RPC, a lost batch), not to fail on a slow CI runner.
/// A test that flakes on load is worse than no test: every threshold
/// below was measured first, then multiplied.
///
///   * fee-register filtering — the fee_management_screen:192 predicate
///     (student name / class substring) over a 10,000-row register.
///   * fee aggregation — the fee-history fold + formatPK over 10,000
///     fees (the parent summary-card math).
///   * per-row view work — FeeRecordView construction + chip/label reads
///     for 5,000 fees (what the finance register does per row).
///   * sync push batch — 25 claimed rows through the real SyncEngine
///     with a 20 ms/row scriptable transport: sequential would cost
///     500 ms; the bounded-concurrency batch must finish well under it.

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/sync/sync_engine.dart';
import 'package:madrasa_360/core/utils/money_format.dart';
import 'package:madrasa_360/data/local/app_database.dart' as adb;
import 'package:madrasa_360/data/models/fee.dart';
import 'package:madrasa_360/presentation/viewmodels/finance/financial_views.dart';

Fee _fee(int i) => Fee(
      id: 'f$i',
      tenantId: 't1',
      studentId: 's${i % 500}',
      studentName: 'طالب علم ${i % 500}',
      studentClass: 'جماعت ${i % 8 + 1}',
      month: '2026-09',
      amountDue: 1500,
      amountPaid: (i % 3) * 500.0,
      dueDate: '2026-09-30',
      status: FeeStatus.pending,
    );

/// Mirrors the fee-register search predicate
/// (fee_management_screen.dart:192-193): name or class substring.
List<Fee> _filterFees(List<Fee> fees, String query) {
  final q = query.toLowerCase();
  return fees
      .where((r) =>
          r.studentName.toLowerCase().contains(q) ||
          r.studentClass.toLowerCase().contains(q))
      .toList();
}

/// Minimal scriptable transport with a fixed per-call delay.
class _SlowTransport implements SyncTransport {
  _SlowTransport(this.delayPerCall);

  final Duration delayPerCall;

  @override
  Future<Map<String, dynamic>?> applyOp(Map<String, Object?> params) async {
    await Future<void>.delayed(delayPerCall);
    return {'ok': true, 'new_revision': 1};
  }

  @override
  Future<ServerRowFetch> fetchRow(
      String table, String tenantId, String id) async {
    return const ServerRowAbsent();
  }

  @override
  Future<List<Map<String, dynamic>>> fetchLivePage({
    required String table,
    required String tenantId,
    required int afterVersion,
    required int limit,
  }) async {
    return [];
  }

  @override
  Future<List<Map<String, dynamic>>> fetchTombstonePage({
    required String table,
    required String tenantId,
    required int afterVersion,
    required int limit,
  }) async {
    return [];
  }
}

void main() {
  group('perf regression (REG-P3-064) — generous thresholds', () {
    test('fee-register filtering over 10,000 rows stays fast', () {
      final fees = List.generate(10000, _fee);
      final stopwatch = Stopwatch()..start();
      var hits = 0;
      for (var i = 0; i < 20; i++) {
        hits += _filterFees(fees, 'طالب علم 42').length;
      }
      stopwatch.stop();
      expect(hits, greaterThan(0));
      // 20 full-register filters; measured ~tens of ms. A 10x
      // regression (e.g. per-row regex recompile) still passes 2 s.
      expect(stopwatch.elapsedMilliseconds, lessThan(2000),
          reason: '20 × filter over 10k fees took '
              '${stopwatch.elapsedMilliseconds} ms');
    });

    test('fee aggregation + formatPK over 10,000 fees stays fast', () {
      final fees = List.generate(10000, _fee);
      final stopwatch = Stopwatch()..start();
      var totalDue = 0.0;
      var totalPaid = 0.0;
      for (var i = 0; i < 20; i++) {
        totalDue = fees.fold<double>(0, (sum, f) => sum + f.amountDue);
        totalPaid = fees.fold<double>(0, (sum, f) => sum + f.amountPaid);
        // The summary card formats each total (grouping, not raw ints).
        formatPK(totalDue);
        formatPK(totalPaid);
        formatPK(totalDue - totalPaid);
      }
      stopwatch.stop();
      expect(totalDue, 15000000);
      expect(stopwatch.elapsedMilliseconds, lessThan(2000),
          reason: '20 × aggregate over 10k fees took '
              '${stopwatch.elapsedMilliseconds} ms');
    });

    test('per-row FeeRecordView work over 5,000 fees stays fast', () {
      final fees = List.generate(5000, _fee);
      final stopwatch = Stopwatch()..start();
      var paid = 0;
      for (final fee in fees) {
        final view = FeeRecordView(fee);
        // Exactly what the register reads per row: chip, progress,
        // and the three money labels.
        view.chipKind;
        view.progress;
        view.amountDueLabel;
        view.amountPaidLabel;
        view.remainingLabel;
        if (view.isFullyPaid) paid++;
      }
      stopwatch.stop();
      expect(paid, greaterThanOrEqualTo(0));
      expect(stopwatch.elapsedMilliseconds, lessThan(2000),
          reason: 'FeeRecordView over 5k fees took '
              '${stopwatch.elapsedMilliseconds} ms');
    });

    test('sync push batch: 25 rows drain well under the sequential floor',
        () async {
      final db = adb.AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final engine = SyncEngine(
        db: db,
        tenantId: 't1',
        transport: _SlowTransport(const Duration(milliseconds: 20)),
        isOnlineOverride: () async => true,
      );
      for (var i = 0; i < 25; i++) {
        await db.transaction(() async {
          await SyncEngine.writeLocalRow(
            db,
            table: 'students',
            id: 's$i',
            tenantId: 't1',
            indexed: {'name': 'Student $i'},
            data: {'name': 'Student $i'},
          );
          await SyncQueue.enqueue(
            db,
            tenantId: 't1',
            entity: 'students',
            entityId: 's$i',
            operation: 'create',
            payload: {'name': 'Student $i', 'tenant_id': 't1'},
            baseRevision: 0,
          );
        });
      }

      final stopwatch = Stopwatch()..start();
      await engine.pushOnce();
      stopwatch.stop();

      // Sequential floor: 25 × 20 ms = 500 ms. The pool of 4 finishes
      // in ~7 rounds (~140 ms). 400 ms still leaves room for a loaded
      // runner while catching a return to sequential pushing.
      expect(stopwatch.elapsedMilliseconds, lessThan(400),
          reason: '25-row push took ${stopwatch.elapsedMilliseconds} ms');
      final done = await db
          .customSelect(
            "SELECT COUNT(*) AS c FROM sync_queue WHERE sync_status = 'done'",
          )
          .get();
      expect((done.single.data['c'] as num).toInt(), 25);
    });
  });
}
