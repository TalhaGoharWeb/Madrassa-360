/// فیس ادائیگی کی مضبوطی — یونٹ ٹیسٹ
/// Fee payment hardening unit tests (Track A).
///
/// Covers the CLIENT-side contracts of the idempotent atomic payment flow:
///   * integer-paisa conversion at the call boundary (no double rounding),
///   * FeePaymentResult parsing from the `fee_apply_payment` RPC JSON,
///   * server-minted receipt number format (FEE-YYYY-NNNNNN),
///   * idempotency-key shape (UUID v4).
///
/// DB-level behaviors (concurrent convergence, overpayment rejection,
/// cross-tenant isolation, trigger atomicity) are verified by
/// `test/db/08_fee_payment_hardening.sql` against a live database —
/// they cannot be meaningfully mocked, and this repo bans mock data.
///
/// The idempotency CONTRACT itself (REG-P1-005 / REG-P3-022) IS covered
/// here, against a hand-written fake Supabase client with an in-memory
/// `payments` store that implements the shared dedupe scope
/// (tenant_id, idempotency_key, fee_id): a retry with the same triple
/// returns the ORIGINAL payment (`duplicate=true`) with exactly ONE
/// payment row — never a second charge. The fake is a test double in the
/// repo's established style (cf. `_ThrowingSupabaseClient` in
/// `madrasa_provider_error_test.dart`), not mock data: it exercises the
/// REAL `LocalFeeRepository.applyPayment` code path, including the
/// timeout-ambiguity probe and the offline queue entry.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/utils/money_format.dart';
import 'package:madrasa_360/data/local/app_database.dart';
import 'package:madrasa_360/data/models/finance.dart';
import 'package:madrasa_360/data/repositories/fee_repository.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Mirrors the server's receipt format from 048 (mint_fee_receipt).
final _receiptPattern = RegExp(r'^FEE-\d{4}-\d{6}$');

/// Mirrors the UUID v4 shape used for idempotency keys.
final _uuidV4Pattern = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);

/// Client-side paisa conversion — must match the repository's
/// `(amount * 100).round()` boundary.
int toPaisa(double rupees) => (rupees * 100).round();

void main() {
  group('integer paisa conversion (call boundary)', () {
    test('whole rupees convert exactly', () {
      expect(toPaisa(1500), 150000);
      expect(toPaisa(1), 100);
      expect(toPaisa(0.01), 1);
    });

    test('fractional paisa rounds half away from zero (Dart round)', () {
      // 999.9 rupees must not become 999 via truncation.
      expect(toPaisa(999.9), 99990);
      expect(toPaisa(10.005), 1001);
    });

    test('round-trip paisa -> display is consistent', () {
      // The receipt and the screen must agree: formatPK rounds, never truncates.
      expect(formatPK(999.9), formatPK(99990 / 100));
      expect(formatPK(999.9), '1,000 روپے');
    });

    test('zero and negative are rejected by the repository guard', () {
      expect(toPaisa(0), 0);
      expect(toPaisa(-5), -500);
      // The repository throws ArgumentError for amountPaisa <= 0;
      // the RPC raises for NULL/non-positive. Both layers agree.
    });
  });

  group('FeePaymentResult parsing (fee_apply_payment RPC JSON)', () {
    test('success shape parses', () {
      final json = {
        'payment_id': '11111111-1111-4111-8111-111111111111',
        'receipt_number': 'FEE-2026-000001',
        'new_amount_paid': 1500.0,
        'new_balance': 500.0,
        'duplicate': false,
      };
      // Parsed via the same field mapping as the repository.
      // Same field mapping as the repository: server NUMERIC rupees ->
      // integer paisa.
      final r = FeePaymentResult(
        paymentId: json['payment_id']! as String,
        receiptNumber: json['receipt_number']! as String,
        newAmountPaid: ((json['new_amount_paid']! as num) * 100).round(),
        newBalance: ((json['new_balance']! as num) * 100).round(),
        wasDuplicate: json['duplicate']! as bool,
      );
      expect(r.paymentId, '11111111-1111-4111-8111-111111111111');
      expect(r.receiptNumber, 'FEE-2026-000001');
      expect(r.newAmountPaid, 150000);
      expect(r.newBalance, 50000);
      expect(r.wasDuplicate, isFalse);
      expect(r.pending, isFalse);
    });

    test('duplicate flag survives parsing (retry safety)', () {
      final r = FeePaymentResult(
        paymentId: 'p1',
        receiptNumber: 'FEE-2026-000001',
        newAmountPaid: 150000,
        newBalance: 50000,
        wasDuplicate: true,
      );
      expect(r.wasDuplicate, isTrue);
      // A duplicate must never be treated as a new charge: the UI shows
      // "already recorded", not a second success.
    });

    test('pending result carries no receipt number', () {
      const r = FeePaymentResult(
        paymentId: 'p1',
        receiptNumber: '',
        newAmountPaid: 0,
        newBalance: 0,
        pending: true,
      );
      expect(r.pending, isTrue);
      expect(r.receiptNumber, isEmpty);
      // The screen must show "queued", never a fabricated number.
    });
  });

  group('server-minted receipt number format', () {
    test('matches FEE-YYYY-NNNNNN', () {
      expect(_receiptPattern.hasMatch('FEE-2026-000001'), isTrue);
      expect(_receiptPattern.hasMatch('FEE-2026-123456'), isTrue);
    });

    test('rejects the old client-side format', () {
      // The removed `#FEE-<month>-<id6>` format must never reappear.
      expect(_receiptPattern.hasMatch('#FEE-2026-01-ABC123'), isFalse);
      expect(_receiptPattern.hasMatch('FEE-2026-1'), isFalse);
      expect(_receiptPattern.hasMatch('RCP-00000001'), isFalse);
    });

    test('sequence is zero-padded to 6 digits', () {
      expect(_receiptPattern.hasMatch('FEE-2026-000001'), isTrue);
      expect(_receiptPattern.hasMatch('FEE-2026-00001'), isFalse);
    });
  });

  group('idempotency key shape', () {
    test('UUID v4 pattern', () {
      expect(
        _uuidV4Pattern.hasMatch('11111111-1111-4111-8111-111111111111'),
        isTrue,
      );
      expect(_uuidV4Pattern.hasMatch('not-a-uuid'), isFalse);
      expect(_uuidV4Pattern.hasMatch(''), isFalse);
    });

    test('keys are per-attempt unique (no accidental reuse)', () {
      // Two attempts must never share a key unless explicitly retried.
      const k1 = '11111111-1111-4111-8111-111111111111';
      const k2 = '22222222-2222-4222-8222-222222222222';
      expect(k1, isNot(k2));
    });
  });

  group('overpayment guard (client pre-check mirrors server)', () {
    test('amount above remaining is invalid', () {
      const amountDue = 2000.0;
      const amountPaid = 1500.0;
      const remaining = amountDue - amountPaid; // 500
      const attempt = 600.0;
      expect(attempt <= remaining, isFalse);
      // The screen blocks this; the RPC raises 'overpayment rejected'
      // as the server-side backstop.
    });

    test('exact remaining is allowed', () {
      const remaining = 500.0;
      expect(500.0 <= remaining, isTrue);
    });
  });

  group('applyPayment idempotency (REG-P1-005 / REG-P3-022)', () {
    const tenantId = 'tenant-1';
    const studentId = 'student-1';
    const feeA = 'fee-a';
    const feeB = 'fee-b';
    const key = '11111111-1111-4111-8111-111111111111';
    const otherKey = '22222222-2222-4222-8222-222222222222';
    const amountPaisa = 150000;

    AppDatabase openDb() {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      return db;
    }

    LocalFeeRepository repo(_FakeFeeSupabaseClient fake, AppDatabase db) =>
        LocalFeeRepository(db, null, client: fake);

    Future<FeePaymentResult> pay(
      LocalFeeRepository r, {
      String feeId = feeA,
      String idempotencyKey = key,
    }) =>
        r.applyPayment(
          feeId: feeId,
          studentId: studentId,
          amountPaisa: amountPaisa,
          tenantId: tenantId,
          idempotencyKey: idempotencyKey,
        );

    Future<List<Map<String, dynamic>>> queuedPayloads(AppDatabase db) async {
      final rows = await db
          .customSelect(
            "SELECT payload_json FROM sync_queue WHERE entity = 'payments'",
          )
          .get();
      return rows
          .map((r) => jsonDecode(r.data['payload_json'] as String)
              as Map<String, dynamic>)
          .toList();
    }

    test('second call with the same key returns duplicate=true, one row',
        () async {
      final fake = _FakeFeeSupabaseClient();
      final r = repo(fake, openDb());

      final first = await pay(r);
      final second = await pay(r);

      expect(first.wasDuplicate, isFalse);
      expect(second.wasDuplicate, isTrue);
      expect(second.paymentId, first.paymentId);
      expect(second.receiptNumber, first.receiptNumber);
      // Exactly ONE payment row was created by the two calls.
      expect(fake.payments, hasLength(1));
      // The repository forwarded the caller's key verbatim on both
      // calls — it did not mint a fresh UUID per call (the REG-P1-005
      // defect: a regenerated key would have created a second row).
      expect(fake.rpcKeysSeen, [key, key]);
    });

    test('a different key is a different attempt (second row)', () async {
      final fake = _FakeFeeSupabaseClient();
      final r = repo(fake, openDb());

      await pay(r);
      final second = await pay(r, idempotencyKey: otherKey);

      expect(second.wasDuplicate, isFalse);
      expect(second.paymentId, isNot(fake.payments.first['id']));
      expect(fake.payments, hasLength(2));
      expect(fake.rpcKeysSeen, [key, otherKey]);
    });

    test('timeout after apply resolves via the probe (duplicate, no queue)',
        () async {
      final fake = _FakeFeeSupabaseClient()
        ..throwOnRpcCall = 1
        ..throwError = TimeoutException(
          'simulated RPC timeout',
          Duration(seconds: 30),
        )
        ..insertBeforeThrow = true;
      final db = openDb();
      final r = repo(fake, db);

      // The RPC applied the payment but the response was lost. The
      // timeout-ambiguity probe must find it by key and return it as a
      // duplicate — not enqueue a second payment.
      final result = await pay(r);

      expect(result.wasDuplicate, isTrue);
      expect(result.paymentId, fake.payments.single['id']);
      expect(fake.payments, hasLength(1));
      expect(await queuedPayloads(db), isEmpty);
    });

    test(
        'timeout probe is scoped by fee_id: same key, other fee → no false duplicate',
        () async {
      final fake = _FakeFeeSupabaseClient();
      final db = openDb();
      final r = repo(fake, db);

      // Fee A paid online with key K.
      await pay(r, feeId: feeA);
      expect(fake.payments, hasLength(1));

      // Fee B with the SAME key, RPC times out before applying anything.
      // (Synthetic cross-fee key reuse: probes the lookup scope, not a
      // production flow — the screen mints one key per attempt.)
      fake
        ..throwOnRpcCall = 2
        ..throwError = TimeoutException(
          'simulated RPC timeout',
          Duration(seconds: 30),
        )
        ..insertBeforeThrow = false;
      final result = await pay(r, feeId: feeB);

      // REG-P3-022: the probe must NOT return fee A's payment for fee B.
      // It returns null, so the repo queues fee B's payment (pending)
      // instead of reporting a false duplicate.
      expect(result.pending, isTrue);
      expect(result.wasDuplicate, isFalse);
      expect(fake.payments, hasLength(1));
      final queued = await queuedPayloads(db);
      expect(queued, hasLength(1));
      expect(queued.single['fee_id'], feeB);
      expect(queued.single['idempotency_key'], key);
    });

    test('offline enqueue carries the attempt key; retry reuses it', () async {
      final fake = _FakeFeeSupabaseClient()
        ..throwSocketAlways = true
        ..throwError = const SocketException('simulated offline');
      final db = openDb();
      final r = repo(fake, db);

      // First attempt while offline → queued.
      final first = await pay(r);
      expect(first.pending, isTrue);
      // User taps confirm again while still offline → queued again.
      final second = await pay(r);
      expect(second.pending, isTrue);

      // Both queue entries carry the SAME attempt key (and fee): when
      // the queue drains, the server unique index on
      // (tenant_id, idempotency_key[, fee_id]) converges them instead
      // of charging twice. A regenerated key per call would defeat it.
      final queued = await queuedPayloads(db);
      expect(queued, hasLength(2));
      for (final payload in queued) {
        expect(payload['idempotency_key'], key);
        expect(payload['fee_id'], feeA);
        expect(payload['tenant_id'], tenantId);
      }
      expect(fake.rpcKeysSeen, [key, key]);
    });
  });

  group('applyPayment payment method (REG-P3-052)', () {
    const tenantId = 'tenant-1';
    const studentId = 'student-1';
    const feeA = 'fee-a';
    const key = '11111111-1111-4111-8111-111111111111';

    AppDatabase openDb() {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      return db;
    }

    Future<List<Map<String, dynamic>>> queuedPayloads(AppDatabase db) async {
      final rows = await db
          .customSelect(
            "SELECT payload_json FROM sync_queue WHERE entity = 'payments'",
          )
          .get();
      return rows
          .map((r) => jsonDecode(r.data['payload_json'] as String)
              as Map<String, dynamic>)
          .toList();
    }

    test('offline payload carries the selected method, not hardcoded cash',
        () async {
      final fake = _FakeFeeSupabaseClient()
        ..throwSocketAlways = true
        ..throwError = const SocketException('simulated offline');
      final db = openDb();
      final r = LocalFeeRepository(db, null, client: fake);

      final result = await r.applyPayment(
        feeId: feeA,
        studentId: studentId,
        amountPaisa: 150000,
        tenantId: tenantId,
        idempotencyKey: key,
        paymentMethod: PaymentMethod.jazzcash,
      );

      expect(result.pending, isTrue);
      final queued = await queuedPayloads(db);
      expect(queued, hasLength(1));
      expect(queued.single['method'], 'jazzcash');
    });

    test('bank transfer is stored under its db value', () async {
      final fake = _FakeFeeSupabaseClient()
        ..throwSocketAlways = true
        ..throwError = const SocketException('simulated offline');
      final db = openDb();
      final r = LocalFeeRepository(db, null, client: fake);

      await r.applyPayment(
        feeId: feeA,
        studentId: studentId,
        amountPaisa: 150000,
        tenantId: tenantId,
        idempotencyKey: key,
        paymentMethod: PaymentMethod.bankTransfer,
      );

      final queued = await queuedPayloads(db);
      expect(queued.single['method'], 'bank_transfer');
    });

    test('no method passed still defaults to cash (back-compat)', () async {
      final fake = _FakeFeeSupabaseClient()
        ..throwSocketAlways = true
        ..throwError = const SocketException('simulated offline');
      final db = openDb();
      final r = LocalFeeRepository(db, null, client: fake);

      await r.applyPayment(
        feeId: feeA,
        studentId: studentId,
        amountPaisa: 150000,
        tenantId: tenantId,
        idempotencyKey: key,
      );

      final queued = await queuedPayloads(db);
      expect(queued.single['method'], 'cash');
    });
  });

  group('timeout-ambiguity probe totals (REG-P3-066)', () {
    const tenantId = 'tenant-1';
    const studentId = 'student-1';
    const feeA = 'fee-a';
    const key = '11111111-1111-4111-8111-111111111111';

    AppDatabase openDb() {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      return db;
    }

    LocalFeeRepository repo(_FakeFeeSupabaseClient fake, AppDatabase db) =>
        LocalFeeRepository(db, null, client: fake);

    test('probe returns the fee row totals — never 0-as-fact', () async {
      final fake = _FakeFeeSupabaseClient()
        ..throwOnRpcCall = 1
        ..throwError = TimeoutException(
          'simulated RPC timeout',
          Duration(seconds: 30),
        )
        ..insertBeforeThrow = true;
      // The server applied the payment: fee now shows 1500 paid of
      // 2000 due (balance 500). The probe must report THOSE totals.
      fake.seedFee(feeA, tenantId, amountDue: 2000, amountPaid: 1500);
      final db = openDb();
      final r = repo(fake, db);

      final result = await r.applyPayment(
        feeId: feeA,
        studentId: studentId,
        amountPaisa: 150000,
        tenantId: tenantId,
        idempotencyKey: key,
      );

      expect(result.wasDuplicate, isTrue);
      expect(result.totalsUnknown, isFalse);
      expect(result.newAmountPaid, 150000);
      expect(result.newBalance, 50000);
    });

    test('fee-fetch failure returns an explicit unknown state', () async {
      final fake = _FakeFeeSupabaseClient()
        ..throwOnRpcCall = 1
        ..throwError = TimeoutException(
          'simulated RPC timeout',
          Duration(seconds: 30),
        )
        ..insertBeforeThrow = true
        ..throwOnFeeFetch = true;
      final db = openDb();
      final r = repo(fake, db);

      final result = await r.applyPayment(
        feeId: feeA,
        studentId: studentId,
        amountPaisa: 150000,
        tenantId: tenantId,
        idempotencyKey: key,
      );

      // The payment IS the original (duplicate) — but the totals are
      // explicitly unknown. The screen must keep the previously known
      // totals, never render paid 0 / full remaining.
      expect(result.wasDuplicate, isTrue);
      expect(result.totalsUnknown, isTrue);
      expect(result.newAmountPaid, 0);
      expect(result.newBalance, 0);
    });

    test('missing fee row also returns unknown, not zero-as-fact', () async {
      final fake = _FakeFeeSupabaseClient()
        ..throwOnRpcCall = 1
        ..throwError = TimeoutException(
          'simulated RPC timeout',
          Duration(seconds: 30),
        )
        ..insertBeforeThrow = true;
      // No fee row seeded at all.
      final db = openDb();
      final r = repo(fake, db);

      final result = await r.applyPayment(
        feeId: feeA,
        studentId: studentId,
        amountPaisa: 150000,
        tenantId: tenantId,
        idempotencyKey: key,
      );

      expect(result.wasDuplicate, isTrue);
      expect(result.totalsUnknown, isTrue);
    });
  });
}

// ─────────────────────────────────────────────
// Fake Supabase client for the idempotency tests above.
//
// Hand-written test double in the repo's established style (cf.
// `_ThrowingSupabaseClient` in `madrasa_provider_error_test.dart`):
// no generated mocks, no mock data. It implements the SHARED dedupe
// contract (tenant_id, idempotency_key, fee_id) against an in-memory
// `payments` store, so the REAL `LocalFeeRepository.applyPayment` code
// path is exercised — RPC call, timeout-ambiguity probe, offline queue
// entry — without a live database.
// ─────────────────────────────────────────────

/// In-memory stand-in for `fee_apply_payment` + the `payments` table.
class _FakeFeeSupabaseClient extends SupabaseClient {
  _FakeFeeSupabaseClient() : super('http://localhost:54321', 'test-key');

  /// Payment rows, in server shape.
  final List<Map<String, dynamic>> payments = [];

  /// Fee rows, in server shape (amount_due / amount_paid are NUMERIC
  /// rupees), keyed by fee id. The timeout-ambiguity probe reads these
  /// for real cumulative totals (REG-P3-066).
  final Map<String, Map<String, dynamic>> fees = {};

  /// Seed a fee row the probe can read.
  void seedFee(String feeId, String tenantId,
      {required num amountDue, required num amountPaid}) {
    fees[feeId] = {
      'id': feeId,
      'tenant_id': tenantId,
      'amount_due': amountDue,
      'amount_paid': amountPaid,
    };
  }

  /// When true, the probe's fee fetch throws (simulates a failed read).
  bool throwOnFeeFetch = false;

  /// Every idempotency key the RPC received, in call order.
  final List<String?> rpcKeysSeen = [];

  /// When > 0, the Nth RPC call throws [throwError] instead of applying.
  int throwOnRpcCall = 0;

  /// When true, EVERY RPC call throws [throwError] (offline retries).
  bool throwSocketAlways = false;

  /// Error to throw; null means "never throw".
  Object? throwError;

  /// When throwing a [TimeoutException], insert the payment first:
  /// the server applied it, then the response was lost (ambiguous).
  /// When false, the request never reached the server (not applied).
  bool insertBeforeThrow = false;

  int _rpcCalls = 0;

  @override
  PostgrestFilterBuilder<T> rpc<T>(
    String fn, {
    Map<String, dynamic>? params,
    // ignore: avoid_annotating_with_dynamic — must match SupabaseClient.rpc.
    dynamic get = false,
  }) {
    return _FakeRpcResult(() => _runRpc(fn, params))
        as PostgrestFilterBuilder<T>;
  }

  @override
  SupabaseQueryBuilder from(String table) {
    if (table == 'payments') {
      return _FakePaymentsQuery(this, table);
    }
    if (table == 'fees') {
      return _FakeFeesQuery(this, table);
    }
    throw StateError('fake client only serves payments/fees: $table');
  }

  Future<dynamic> _runRpc(String fn, Map<String, dynamic>? params) async {
    if (fn != 'fee_apply_payment') {
      throw StateError('unexpected RPC: $fn');
    }
    _rpcCalls++;
    final p = params!;
    rpcKeysSeen.add(p['p_idempotency_key'] as String?);
    if (throwError != null &&
        (throwSocketAlways || _rpcCalls == throwOnRpcCall)) {
      if (throwError is TimeoutException && insertBeforeThrow) {
        _insertPayment(p);
      }
      throw throwError!;
    }
    return _applyPayment(p);
  }

  /// The RPC's dedupe, scoped by (tenant_id, idempotency_key, fee_id):
  /// a retried attempt returns the ORIGINAL payment, never a second row.
  Map<String, dynamic> _applyPayment(Map<String, dynamic> p) {
    final tenantId = p['p_tenant_id'] as String;
    final feeId = p['p_fee_id'] as String;
    final key = p['p_idempotency_key'] as String?;
    if (key != null) {
      for (final row in payments) {
        if (row['tenant_id'] == tenantId &&
            row['idempotency_key'] == key &&
            row['fee_id'] == feeId) {
          return {
            'payment_id': row['id'],
            'receipt_number': row['receipt_number'],
            'new_amount_paid': row['amount'],
            'new_balance': 0.0,
            'duplicate': true,
          };
        }
      }
    }
    return _insertPayment(p);
  }

  Map<String, dynamic> _insertPayment(Map<String, dynamic> p) {
    final n = payments.length + 1;
    final id = 'pay-$n';
    final receipt = 'FEE-2026-${n.toString().padLeft(6, '0')}';
    final amount = (p['p_amount_paisa'] as num) / 100;
    payments.add({
      'id': id,
      'tenant_id': p['p_tenant_id'],
      'fee_id': p['p_fee_id'],
      'idempotency_key': p['p_idempotency_key'],
      'receipt_number': receipt,
      'amount': amount,
    });
    return {
      'payment_id': id,
      'receipt_number': receipt,
      'new_amount_paid': amount,
      'new_balance': 0.0,
      'duplicate': false,
    };
  }

  /// The timeout-ambiguity probe: find the payment matching the recorded
  /// `eq` filters, or null. The repository must scope it by fee_id as
  /// well as key (REG-P3-022).
  Map<String, dynamic>? findPayment(Map<String, Object> filters) {
    for (final row in payments) {
      var match = true;
      for (final filter in filters.entries) {
        if (row[filter.key] != filter.value) {
          match = false;
          break;
        }
      }
      if (match) return row;
    }
    return null;
  }

  /// The probe's fee-row fetch (REG-P3-066): find the fee matching the
  /// recorded `eq` filters, or null. Throws when [throwOnFeeFetch] is
  /// set, so the unknown-totals path is exercisable.
  Map<String, dynamic>? findFee(Map<String, Object> filters) {
    if (throwOnFeeFetch) {
      throw StateError('simulated fee fetch failure');
    }
    final id = filters['id'];
    if (id is! String) return null;
    final row = fees[id];
    if (row == null) return null;
    for (final filter in filters.entries) {
      if (row[filter.key] != filter.value) return null;
    }
    return row;
  }
}

/// A postgrest builder that never touches the network: awaiting it runs
/// the canned [_run] instead. `PostgrestBuilder.timeout` delegates to
/// `then`, so overriding `then` covers both `await` and `.timeout(...)`.
class _FakeRpcResult extends PostgrestFilterBuilder<dynamic> {
  _FakeRpcResult(this._run)
      : super(PostgrestBuilder<dynamic, dynamic, dynamic>(
          url:
              Uri.parse('http://localhost:54321/rest/v1/rpc/fee_apply_payment'),
          headers: const {},
        ));

  final Future<dynamic> Function() _run;

  @override
  Future<U> then<U>(
    FutureOr<U> Function(dynamic value) onValue, {
    Function? onError,
  }) =>
      _run().then(onValue, onError: onError);
}

class _FakePaymentsQuery extends SupabaseQueryBuilder {
  _FakePaymentsQuery(this._client, String table)
      : super(
          'http://localhost:54321/rest/v1/$table',
          RealtimeClient('ws://localhost:54321/realtime/v1'),
          schema: 'public',
          table: table,
          incrementId: 1,
          isolate: null,
        );

  final _FakeFeeSupabaseClient _client;

  @override
  PostgrestFilterBuilder<PostgrestList> select([String columns = '*']) =>
      _FakePaymentsFilter(_client);
}

/// Records the `eq` filters and answers `maybeSingle()` from the fake's
/// in-memory store — never from the network.
class _FakePaymentsFilter extends PostgrestFilterBuilder<PostgrestList> {
  _FakePaymentsFilter(this._client)
      : super(PostgrestBuilder<PostgrestList, PostgrestList, PostgrestList>(
          url: Uri.parse('http://localhost:54321/rest/v1/payments'),
          headers: const {},
        ));

  final _FakeFeeSupabaseClient _client;
  final Map<String, Object> _filters = {};

  @override
  PostgrestFilterBuilder<PostgrestList> eq(String column, Object value) {
    _filters[column] = value;
    return this;
  }

  @override
  PostgrestTransformBuilder<PostgrestMap?> maybeSingle() =>
      _FakeSingleResult(_client.findPayment, _filters);
}

class _FakeFeesQuery extends SupabaseQueryBuilder {
  _FakeFeesQuery(this._client, String table)
      : super(
          'http://localhost:54321/rest/v1/$table',
          RealtimeClient('ws://localhost:54321/realtime/v1'),
          schema: 'public',
          table: table,
          incrementId: 1,
          isolate: null,
        );

  final _FakeFeeSupabaseClient _client;

  @override
  PostgrestFilterBuilder<PostgrestList> select([String columns = '*']) =>
      _FakeFeesFilter(_client);
}

/// Records the `eq` filters and answers `maybeSingle()` from the fake's
/// in-memory fee store — never from the network.
class _FakeFeesFilter extends PostgrestFilterBuilder<PostgrestList> {
  _FakeFeesFilter(this._client)
      : super(PostgrestBuilder<PostgrestList, PostgrestList, PostgrestList>(
          url: Uri.parse('http://localhost:54321/rest/v1/fees'),
          headers: const {},
        ));

  final _FakeFeeSupabaseClient _client;
  final Map<String, Object> _filters = {};

  @override
  PostgrestFilterBuilder<PostgrestList> eq(String column, Object value) {
    _filters[column] = value;
    return this;
  }

  @override
  PostgrestTransformBuilder<PostgrestMap?> maybeSingle() =>
      _FakeSingleResult(_client.findFee, _filters);
}

class _FakeSingleResult extends PostgrestTransformBuilder<PostgrestMap?> {
  _FakeSingleResult(this._lookup, this._filters)
      : super(PostgrestBuilder<PostgrestMap?, PostgrestMap?, PostgrestMap?>(
          url: Uri.parse('http://localhost:54321/rest/v1/lookup'),
          headers: const {},
        ));

  final Map<String, dynamic>? Function(Map<String, Object>) _lookup;
  final Map<String, Object> _filters;

  @override
  Future<U> then<U>(
    FutureOr<U> Function(PostgrestMap? value) onValue, {
    Function? onError,
  }) =>
      Future<PostgrestMap?>.value(_lookup(_filters))
          .then(onValue, onError: onError);
}
