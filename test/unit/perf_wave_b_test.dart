/// Wave B performance regressions (PERF-C2/C3/H1/H2/H3).
///
/// Proves, against fakes that implement the real contracts:
///  * paged reads return >1,000 rows in full, bounded reads report
///    hasMore honestly, exact counts transfer zero rows;
///  * finance load is bounded slices + server totals, one failing
///    slice does not zero the rest, and a mutation refreshes only
///    the slices it touched;
///  * sync starts itself (initial trigger), repeats on a periodic
///    timer, wakes at backoff expiry, drains >25 rows per cycle,
///    and stops on dispose;
///  * the splash shows an honest error + retry instead of spinning
///    forever when restore exceeds its deadline.
library;

import 'dart:async';

import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/sync/sync_engine.dart';
import 'package:madrasa_360/core/utils/paged_query.dart';
import 'package:madrasa_360/data/local/app_database.dart' as adb;
import 'package:madrasa_360/data/models/finance.dart';
import 'package:madrasa_360/data/repositories/auth_repository.dart';
import 'package:madrasa_360/data/repositories/finance_repository.dart';
import 'package:madrasa_360/presentation/screens/auth/splash_screen.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/finance_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

const _tenant = 't1';

void main() {
  group('paged_query (PERF-H3/C3)', () {
    test('fetchAllPages returns 2,501 rows in 500-row pages', () async {
      final ranges = <(int, int)>[];
      final rows = await fetchAllPages<int>(
        (from, to) async {
          ranges.add((from, to));
          final end = to + 1 > 2501 ? 2501 : to + 1;
          return [
            for (var i = from; i < end; i++) {'n': i}
          ];
        },
        (r) => r['n'] as int,
      );
      expect(rows, hasLength(2501));
      expect(rows.last, 2500);
      // Wave G: first page alone, then parallel speculative
      // batches of 4 — the last batch probes past the end
      // (empty pages discarded), trading a few empty requests
      // for far fewer sequential round trips.
      expect(ranges, [
        (0, 499),
        (500, 999),
        (1000, 1499),
        (1500, 1999),
        (2000, 2499),
        (2500, 2999),
        (3000, 3499),
        (3500, 3999),
        (4000, 4499),
      ]);
    });

    test('fetchAllPages honours an explicit maxRows cap', () async {
      final rows = await fetchAllPages<int>(
        (from, to) async => [
          for (var i = from; i <= to; i++) {'n': i}
        ],
        (r) => r['n'] as int,
        maxRows: 200,
      );
      expect(rows, hasLength(200));
    });

    test('fetchBounded reports hasMore via the sentinel row', () async {
      Future<List<dynamic>> page(int from, int to) async => [
            for (var i = from; i <= to && i < 250; i++) {'n': i}
          ];
      final bounded =
          await fetchBounded<int>(page, (r) => r['n'] as int, limit: 200);
      expect(bounded.items, hasLength(200));
      expect(bounded.hasMore, isTrue);

      final exact = await fetchBounded<int>(
        (from, to) async => [
          for (var i = from; i <= to && i < 200; i++) {'n': i}
        ],
        (r) => r['n'] as int,
        limit: 200,
      );
      expect(exact.items, hasLength(200));
      expect(exact.hasMore, isFalse);
    });

    test('exactCount asks for zero rows and returns the full total', () async {
      final fake = _CountFilter(total: 1500);
      final n = await exactCount(fake);
      expect(n, 1500);
      expect(fake.limitSeen, 0);
      expect(fake.countOptionSeen, sb.CountOption.exact);
    });
  });

  group('finance slices (PERF-C2)', () {
    ProviderContainer containerFor(_FakeFinanceRepo repo) {
      final c = ProviderContainer(overrides: [
        currentTenantIdProvider.overrideWithValue(_tenant),
        financeRepositoryProvider.overrideWithValue(repo),
        authRepositoryProvider.overrideWithValue(_FakeAuthRepo()),
        authProvider.overrideWith((ref) {
          final n = AuthNotifier(ref);
          n.state = AuthState.authenticated(
            const AppUser(
              id: 'u1',
              email: 'a@b.c',
              name: 'محاسب',
              role: UserRole.accountant,
            ),
            const {},
          );
          return n;
        }),
      ]);
      addTearDown(c.dispose);
      return c;
    }

    test('load is bounded windows + server totals, hasMore surfaced', () async {
      final repo = _FakeFinanceRepo(ledgerRows: 350, invoiceRows: 10);
      final c = containerFor(repo);
      // First watch triggers the lazy initial load.
      c.read(financeProvider);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final s = c.read(financeProvider);
      expect(s.ledger, hasLength(FinanceNotifier.listLimit));
      expect(s.ledgerHasMore, isTrue);
      expect(s.invoices, hasLength(10));
      expect(s.invoicesHasMore, isFalse);
      // Totals from the server aggregate, NOT the 200-row fold
      // (fold would be 200 × 100 paisa).
      expect(s.totalIncome, 999900);
      expect(s.totalsUnavailable, isFalse);
      // Bounded: every list fetch carried the 201-row sentinel cap.
      expect(repo.limitsSeen['ledger'], FinanceNotifier.listLimit + 1);
      expect(repo.limitsSeen['invoices'], FinanceNotifier.listLimit + 1);
    });

    test('one failing slice keeps the other slices real', () async {
      final repo = _FakeFinanceRepo(ledgerRows: 5, invoiceRows: 7)
        ..failInvoices = true;
      final c = containerFor(repo);
      c.read(financeProvider);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final s = c.read(financeProvider);
      expect(s.ledger, hasLength(5));
      expect(s.totalIncome, 999900);
      expect(s.error, isNotNull);
    });

    test('createInvoice refreshes only the invoices slice', () async {
      final repo = _FakeFinanceRepo(ledgerRows: 5, invoiceRows: 7);
      final c = containerFor(repo);
      c.read(financeProvider);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      repo.calls.clear();
      final err = await c.read(financeProvider.notifier).createInvoice(
        studentId: 's1',
        issueDate: DateTime(2026, 1, 1),
        dueDate: DateTime(2026, 1, 31),
        items: const [
          InvoiceItem(
              tenantId: _tenant, description: 'فیس', unitAmount: 100000),
        ],
      );
      expect(err, isNull);
      expect(repo.calls, contains('createInvoice'));
      expect(repo.calls, contains('invoices'));
      expect(repo.calls, isNot(contains('ledger')));
      expect(repo.calls, isNot(contains('payments')));
      expect(repo.calls, isNot(contains('expenses')));
      expect(repo.calls, isNot(contains('accounts')));
    });
  });

  group('sync timers (PERF-H2)', () {
    Future<adb.AppDatabase> openDb() async {
      final db = adb.AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      return db;
    }

    Future<void> enqueue(adb.AppDatabase db, int n, {int from = 0}) async {
      for (var i = from; i < from + n; i++) {
        await db.transaction(() async {
          await SyncEngine.writeLocalRow(
            db,
            table: 'students',
            id: 's$i',
            tenantId: _tenant,
            indexed: {'name': 'Student $i'},
            data: {'name': 'Student $i'},
          );
          await SyncQueue.enqueue(
            db,
            tenantId: _tenant,
            entity: 'students',
            entityId: 's$i',
            operation: 'create',
            payload: {'name': 'Student $i', 'tenant_id': _tenant},
            baseRevision: 0,
          );
        });
      }
    }

    Future<int> doneCount(adb.AppDatabase db) async {
      final rows = await db
          .customSelect(
            "SELECT COUNT(*) AS c FROM sync_queue WHERE sync_status = 'done'",
          )
          .get();
      return (rows.single.data['c'] as num).toInt();
    }

    Future<void> until(Future<bool> Function() cond, String what) async {
      for (var i = 0; i < 100; i++) {
        if (await cond()) return;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      fail('timed out waiting for $what');
    }

    test('start() triggers an initial sync and drains >25 rows', () async {
      final db = await openDb();
      await enqueue(db, 60);
      final transport = _CountingTransport();
      final engine = SyncEngine(
        db: db,
        tenantId: _tenant,
        transport: transport,
        isOnlineOverride: () async => true,
        periodicInterval: const Duration(hours: 1),
      );
      addTearDown(engine.dispose);
      engine.start(); // no manual syncNow, no connectivity event
      await until(() async => await doneCount(db) == 60, 'initial drain');
      expect(transport.applyCalls, 60);
    });

    test('periodic timer re-runs sync; dispose stops it', () async {
      final db = await openDb();
      final transport = _CountingTransport();
      final engine = SyncEngine(
        db: db,
        tenantId: _tenant,
        transport: transport,
        isOnlineOverride: () async => true,
        periodicInterval: const Duration(milliseconds: 120),
      );
      engine.start();
      await Future<void>.delayed(const Duration(milliseconds: 150));
      await enqueue(db, 3);
      // No manual trigger: the periodic tick must pick these up.
      await until(() async => await doneCount(db) == 3, 'periodic sync');
      engine.dispose();
      await enqueue(db, 2, from: 100);
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(await doneCount(db), 3, reason: 'dispose must stop timers');
    });

    test('backoff expiry wakes the engine without a manual trigger', () async {
      final db = await openDb();
      await enqueue(db, 1);
      // Park the row in failed/backoff expiring in ~300 ms.
      final expiry = DateTime.now().millisecondsSinceEpoch + 300;
      await db.customUpdate(
        "UPDATE sync_queue SET sync_status = 'failed', retry_count = 1, "
        'next_retry_at = ?',
        variables: [Variable.withInt(expiry)],
      );
      final transport = _CountingTransport();
      final engine = SyncEngine(
        db: db,
        tenantId: _tenant,
        transport: transport,
        isOnlineOverride: () async => true,
        // Periodic far away: only the backoff wake can fire in time.
        periodicInterval: const Duration(hours: 1),
      );
      addTearDown(engine.dispose);
      engine.start();
      await until(() async => await doneCount(db) == 1, 'backoff wake');
    });
  });

  group('splash deadline state (PERF-H1)', () {
    testWidgets('error + retry shown instead of endless spinner',
        (tester) async {
      var retried = false;
      await tester.pumpWidget(
        MaterialApp(
          home: SplashScreen(
            errorMessage: 'جواب میں تاخیر ہوئی',
            onRetry: () => retried = true,
          ),
        ),
      );
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('جواب میں تاخیر ہوئی'), findsOneWidget);
      await tester.tap(find.text('دوبارہ کوشش کریں'));
      expect(retried, isTrue);
    });

    testWidgets('plain splash still shows the spinner', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: SplashScreen()),
      );
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });
  });
}

// ─────────────────────────────────────────────
// Fakes
// ─────────────────────────────────────────────

/// Records limit/count and answers an exact total with zero rows.
// ignore: must_be_immutable
class _CountFilter extends sb.PostgrestFilterBuilder<sb.PostgrestList> {
  _CountFilter({required this.total})
      : super(sb.PostgrestBuilder<sb.PostgrestList, sb.PostgrestList,
            sb.PostgrestList>(
          url: Uri.parse('http://localhost:54321/rest/v1/students'),
          headers: const {},
        ));

  final int total;
  int? limitSeen;
  sb.CountOption? countOptionSeen;

  @override
  sb.PostgrestTransformBuilder<sb.PostgrestList> limit(int count,
      {String? referencedTable}) {
    limitSeen = count;
    return this;
  }

  @override
  sb.ResponsePostgrestBuilder<
      sb.PostgrestResponse<sb.PostgrestList>,
      sb.PostgrestList,
      sb.PostgrestList> count([sb.CountOption option = sb.CountOption.exact]) {
    countOptionSeen = option;
    return _CountResponse(total);
  }
}

class _CountResponse extends sb.ResponsePostgrestBuilder<
    sb.PostgrestResponse<sb.PostgrestList>,
    sb.PostgrestList,
    sb.PostgrestList> {
  _CountResponse(this.total)
      : super(sb.PostgrestBuilder<sb.PostgrestResponse<sb.PostgrestList>,
            sb.PostgrestList, sb.PostgrestList>(
          url: Uri.parse('http://localhost:54321/rest/v1/students'),
          headers: const {},
        ));
  final int total;
  @override
  Future<U> then<U>(
          FutureOr<U> Function(sb.PostgrestResponse<sb.PostgrestList> value)
              onValue,
          {Function? onError}) =>
      Future.value(sb.PostgrestResponse<sb.PostgrestList>(
              data: const [], count: total))
          .then(onValue, onError: onError);
}

class _FakeFinanceRepo implements IFinanceRepository {
  _FakeFinanceRepo({required this.ledgerRows, required this.invoiceRows});

  final int ledgerRows;
  final int invoiceRows;
  bool failInvoices = false;
  final List<String> calls = [];
  final Map<String, int?> limitsSeen = {};

  LedgerTransaction _ledgerRow(int i) => LedgerTransaction(
        id: 'l$i',
        tenantId: _tenant,
        entryDate: DateTime(2026, 1, 1),
        kind: LedgerKind.income,
        amount: 100,
        status: DocStatus.posted,
      );

  Invoice _invoiceRow(int i) => Invoice(
        id: 'inv$i',
        tenantId: _tenant,
        studentId: 's$i',
        issueDate: DateTime(2026, 1, 1),
        dueDate: DateTime(2026, 1, 31),
      );

  @override
  Future<FinanceTotals> getFinanceTotals({required String tenantId}) async {
    calls.add('totals');
    return const FinanceTotals(
      postedIncome: 999900,
      postedExpense: 12300,
      todayIncome: 0,
      todayExpense: 0,
      monthCollected: 0,
      cashBalance: 0,
    );
  }

  @override
  Future<List<LedgerTransaction>> getLedger(
      {required String tenantId, int limit = 200}) async {
    calls.add('ledger');
    limitsSeen['ledger'] = limit;
    return [for (var i = 0; i < ledgerRows && i < limit; i++) _ledgerRow(i)];
  }

  @override
  Future<List<Account>> getAccounts(
      {required String tenantId, int? limit}) async {
    calls.add('accounts');
    return const [];
  }

  @override
  Future<List<Invoice>> getInvoices(
      {required String tenantId,
      String? studentId,
      InvoiceStatus? status,
      int? limit}) async {
    calls.add('invoices');
    limitsSeen['invoices'] = limit;
    if (failInvoices) throw Exception('invoices down');
    final cap = limit ?? invoiceRows;
    return [for (var i = 0; i < invoiceRows && i < cap; i++) _invoiceRow(i)];
  }

  @override
  Future<List<Payment>> getPayments(
      {required String tenantId, String? studentId, int? limit}) async {
    calls.add('payments');
    return const [];
  }

  @override
  Future<List<ExpenseEntry>> getExpenses(
      {required String tenantId, int? limit}) async {
    calls.add('expenses');
    return const [];
  }

  @override
  Future<Invoice> createInvoice(Invoice inv, List<InvoiceItem> items,
      {required String tenantId}) async {
    calls.add('createInvoice');
    return inv;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

class _CountingTransport implements SyncTransport {
  int applyCalls = 0;

  @override
  Future<Map<String, dynamic>?> applyOp(Map<String, Object?> params) async {
    applyCalls++;
    return {'ok': true, 'new_revision': 1};
  }

  @override
  Future<ServerRowFetch> fetchRow(
          String table, String tenantId, String id) async =>
      const ServerRowAbsent();

  @override
  Future<List<Map<String, dynamic>>> fetchLivePage({
    required String table,
    required String tenantId,
    required int afterVersion,
    required int limit,
  }) async =>
      const [];

  @override
  Future<List<Map<String, dynamic>>> fetchTombstonePage({
    required String table,
    required String tenantId,
    required int afterVersion,
    required int limit,
  }) async =>
      const [];
}

class _FakeAuthRepo implements AuthRepository {
  @override
  Stream<sb.AuthState> get authStateChanges => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}
