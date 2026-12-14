/// Demo-data full-coverage guard (091, owner order 2026-12-14:
/// «hr feature hr screen ka demo data hona chahiye, koi screen
/// khaali na rahy»).
///
/// Parses migration 091 and asserts the three demo surfaces stay in
/// lockstep: every table demo_status counts is (a) seeded by
/// demo_install (INSERT INTO or the core seed), (b) deleted by
/// demo_remove scoped (tenant_id, is_demo), and (c) carries an
/// is_demo column (added in 047 or 091). A future module added to
/// one list but not the others fails here instead of leaving an
/// empty screen or orphaned demo rows on the phone.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final sql = File(
    'supabase/migrations/091_demo_data_full_coverage.sql',
  ).readAsStringSync();
  final sql047 = File(
    'supabase/migrations/047_demo_data_flags.sql',
  ).readAsStringSync();

  List<String> quotedIn(String text) =>
      RegExp(r"'(\w+)'").allMatches(text).map((m) => m.group(1)!).toList();

  test('demo_status, demo_remove and is_demo columns cover same tables', () {
    // demo_status table list (first unnest ARRAY in 091).
    final statusBlock = RegExp(
      r'FOR t IN SELECT unnest\(ARRAY\[(.*?)\]\) LOOP',
      dotAll: true,
    ).firstMatch(sql)!.group(1)!;
    final statusTables = quotedIn(statusBlock).toSet();
    expect(statusTables.length, greaterThanOrEqualTo(50),
        reason: 'full-coverage seed must count 50+ tables');

    // demo_remove deletes, each scoped (tenant_id, is_demo).
    final removeDeletes = RegExp(
      r'DELETE FROM public\.(\w+)\s+WHERE tenant_id = p_tenant_id AND is_demo = true',
    ).allMatches(sql).map((m) => m.group(1)!).toSet();
    // transactions uses the robust reference predicate, custom field
    // definitions are deleted before the ordered list.
    final extraDeletes = RegExp(r'DELETE FROM public\.(\w+)')
        .allMatches(sql)
        .map((m) => m.group(1)!)
        .toSet();
    expect(statusTables.difference(extraDeletes), isEmpty,
        reason: 'every counted demo table must be removable');
    expect(removeDeletes.length, greaterThanOrEqualTo(45));

    // is_demo column: added by 047 or 091.
    final flagged = <String>{
      ...quotedIn(
          RegExp(r'demo_tables text\[\] := ARRAY\[(.*?)\];', dotAll: true)
              .firstMatch(sql)!
              .group(1)!),
      ...quotedIn(
          RegExp(r'demo_tables text\[\] := ARRAY\[(.*?)\];', dotAll: true)
              .firstMatch(sql047)!
              .group(1)!),
    };
    expect(statusTables.difference(flagged), isEmpty,
        reason: 'every counted demo table needs an is_demo column');
  });

  test('demo_install seeds every counted table', () {
    final statusBlock = RegExp(
      r'FOR t IN SELECT unnest\(ARRAY\[(.*?)\]\) LOOP',
      dotAll: true,
    ).firstMatch(sql)!.group(1)!;
    final statusTables = quotedIn(statusBlock).toSet();
    final inserted = RegExp(r'INSERT INTO public\.(\w+)')
        .allMatches(sql)
        .map((m) => m.group(1)!)
        .toSet();
    // transactions rows are minted by finance posting triggers and
    // flagged afterwards; tenant_calendar_settings is insert-if-absent.
    final unseeded = statusTables.difference(inserted)..remove('transactions');
    expect(unseeded, isEmpty, reason: 'counted but never seeded: $unseeded');
  });

  test('demo functions stay service-role only + tenant-active gated', () {
    for (final fn in ['demo_status', 'demo_install', 'demo_remove']) {
      expect(
        sql,
        contains('REVOKE ALL ON FUNCTION public.$fn(uuid)'),
        reason: '$fn must be revoked from PUBLIC/anon/authenticated',
      );
    }
    expect('enforce_tenant_active(p_tenant_id)'.allMatches(sql).length,
        greaterThanOrEqualTo(2));
    // Top-up idempotency: core detection + per-section guards.
    expect(sql, contains('v_core := v_existing >= 12'));
    expect(sql, isNot(contains("'already_installed', true")));
  });
}
