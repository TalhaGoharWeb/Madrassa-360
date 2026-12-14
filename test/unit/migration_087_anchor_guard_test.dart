/// Migration 087 staging regression (Wave F addendum 2026-12-14):
/// first staging apply failed `relation "ux_students_id_tenant"
/// already exists`. 073 created that anchor as a plain UNIQUE
/// INDEX (no pg_constraint row), but 087's composite-FK sweep
/// guarded only on pg_constraint. The sweep must skip when the
/// anchor name exists in pg_class (index or constraint) or when
/// any non-partial unique index on exactly (id, tenant_id) exists.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final sql =
      File('supabase/migrations/087_wave_e_security.sql').readAsStringSync();

  test('anchor guard checks pg_class by name, not only pg_constraint', () {
    expect(sql, contains('FROM pg_class c'));
    expect(sql, contains('c.relname = v_anchor'));
  });

  test('anchor guard skips existing unique index on (id, tenant_id)', () {
    expect(sql, contains('FROM pg_index i'));
    expect(sql, contains('i.indisunique'));
    expect(sql, contains('i.indpred IS NULL'));
    expect(sql, contains('i.indnatts = 2'));
  });

  test(
      'indkey containment casts both sides to int[] (staging '
      'integer[] @> smallint[] regression)', () {
    // pg_index.indkey is int2vector, pg_attribute.attnum is int2:
    // int[] @> smallint[] has no operator and failed staging.
    expect(sql, contains("string_to_array(i.indkey::text, ' ')::int[]"));
    expect('attnum::int'.allMatches(sql).length, greaterThanOrEqualTo(2));
    expect(sql, isNot(contains('(SELECT attnum FROM pg_attribute')));
  });

  test('fk guard also checks pg_class name collision', () {
    expect(sql, contains('c.relname = v_fk'));
  });
}
