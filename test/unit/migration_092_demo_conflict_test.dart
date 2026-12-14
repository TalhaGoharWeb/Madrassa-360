/// Migration 092 guard: demo_install must stay conflict-safe
/// against pre-existing NON-demo rows with demo-style keys (live
/// demo-madrassa failure: INV-DEMO-001, is_demo=false).
///
/// The behavioural proof is the staging synthetic run (pre-existing
/// INV-DEMO-001/roll/account/donor/custom-field collisions, partial
/// demo core, install×2 idempotent, remove leaves user rows). This
/// test pins the mechanisms in the SQL so a future redefinition
/// copied from 091 cannot silently drop them.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final sql = File(
    'supabase/migrations/092_demo_install_conflict_safe.sql',
  ).readAsStringSync();

  test('092 redefines demo_install only, service-role only', () {
    expect(sql, contains('CREATE OR REPLACE FUNCTION public.demo_install'));
    expect(
        sql, isNot(contains('CREATE OR REPLACE FUNCTION public.demo_remove')));
    expect(
        sql, isNot(contains('CREATE OR REPLACE FUNCTION public.demo_status')));
    expect(sql, contains('REVOKE ALL ON FUNCTION public.demo_install(uuid)'));
    expect(sql, contains("'092_demo_install_conflict_safe'"));
  });

  test('core keys suffix instead of colliding with non-demo rows', () {
    // invoice / payment receipt / income receipt / roll / account code
    for (final key in [
      'INV-DEMO-',
      'R-DEMO-',
      'IN-DEMO-00',
      'IN-DEMO-',
      'DEMO-2026-',
      'DEMO-ALUM-',
      'CASH-01',
      'BANK-01',
    ]) {
      expect(sql, contains(key), reason: '$key handling missing');
    }
    // suffix loops probe existence across ALL rows, not just demo
    expect(
        'EXIT WHEN NOT EXISTS'.allMatches(sql).length, greaterThanOrEqualTo(8));
    // partial core falls through to lookup-or-insert
    expect(sql, contains("code LIKE 'CASH-01%'"));
  });

  test('module sections skip slots already filled by user rows', () {
    // fees, plans, installments, hostel, transport, alumni, certs
    expect('ON CONFLICT DO NOTHING'.allMatches(sql).length,
        greaterThanOrEqualTo(20));
    // donor phone + custom-field label reuse existing rows
    expect(sql, contains('ux_donors_tenant_phone'));
    expect(sql, contains('(is_demo OR is_active)'));
    // salary posted-month skip
    expect(sql, contains('ux_salary_posted_month'));
  });

  test('never re-flags user rows as demo', () {
    // Only the ledger-transaction flag step may set is_demo = true,
    // and only for transactions referencing demo finance rows.
    final sets = RegExp(r'SET is_demo = true').allMatches(sql).length;
    expect(sets, 1);
    expect(sql, contains('UPDATE public.transactions t SET is_demo = true'));
  });
}
