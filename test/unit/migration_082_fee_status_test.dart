/// Migration 082 live-schema regression (Wave C addendum
/// 2026-12-14): live public.fees has NO status column — the first
/// live apply failed HTTP 400 `column "status" does not exist`
/// because staging's legacy preamble fees table has one. Fee
/// status is client-derived (FeeRecordView / collect-fee) and 082
/// must derive it in SQL with identical semantics.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Dart mirror of the SQL derivation order in 082. If either side
/// changes, this table must change with it.
String deriveFeeStatus({
  required double amountDue,
  required double amountPaid,
  required DateTime? dueDate,
  required DateTime today,
}) {
  if (amountPaid >= amountDue) return 'paid';
  if (dueDate != null && dueDate.isBefore(today)) return 'past_due';
  if (amountPaid > 0) return 'partial';
  return 'pending';
}

void main() {
  final sql =
      File('supabase/migrations/082_perf_aggregates.sql').readAsStringSync();

  group('082 fees.status live-schema regression', () {
    test('no index or direct column reference assumes fees.status', () {
      expect(sql, isNot(contains('(tenant_id, status) WHERE deleted_at')));
      expect(sql,
          contains('DROP INDEX IF EXISTS public.idx_082_fees_tenant_status'));
      // Derived status is computed, never read from the table: the
      // only `f.status` uses are on the live_fees CTE alias.
      expect(sql, contains('END AS status'));
    });

    test('derivation CASE order matches client semantics', () {
      final paid =
          sql.indexOf("WHEN f.amount_paid >= f.amount_due THEN 'paid'");
      final pastDue = sql.indexOf("THEN 'past_due'");
      final partial = sql.indexOf("WHEN f.amount_paid > 0 THEN 'partial'");
      final pending = sql.indexOf("ELSE 'pending'");
      expect(paid, greaterThanOrEqualTo(0));
      expect(pastDue, greaterThan(paid));
      expect(partial, greaterThan(pastDue));
      expect(pending, greaterThan(partial));
      // Both functions derive (dashboard + per-student).
      expect('END AS status'.allMatches(sql).length, 2);
    });

    test('derivation cases (Dart mirror of the SQL)', () {
      final today = DateTime(2026, 12, 14);
      final past = DateTime(2026, 12, 1);
      final future = DateTime(2027, 1, 1);
      // amount_due = 0 edge: remaining <= 0 -> paid.
      expect(
          deriveFeeStatus(
              amountDue: 0, amountPaid: 0, dueDate: past, today: today),
          'paid');
      expect(
          deriveFeeStatus(
              amountDue: 1000, amountPaid: 1000, dueDate: past, today: today),
          'paid');
      expect(
          deriveFeeStatus(
              amountDue: 1000, amountPaid: 1200, dueDate: past, today: today),
          'paid');
      // Overdue outranks partial (chipKind precedence).
      expect(
          deriveFeeStatus(
              amountDue: 1000, amountPaid: 400, dueDate: past, today: today),
          'past_due');
      expect(
          deriveFeeStatus(
              amountDue: 1000, amountPaid: 0, dueDate: past, today: today),
          'past_due');
      // Due today is not past due (strictly before).
      expect(
          deriveFeeStatus(
              amountDue: 1000, amountPaid: 0, dueDate: today, today: today),
          'pending');
      expect(
          deriveFeeStatus(
              amountDue: 1000, amountPaid: 400, dueDate: future, today: today),
          'partial');
      expect(
          deriveFeeStatus(
              amountDue: 1000, amountPaid: 0, dueDate: future, today: today),
          'pending');
      expect(
          deriveFeeStatus(
              amountDue: 1000, amountPaid: 0, dueDate: null, today: today),
          'pending');
    });
  });
}
