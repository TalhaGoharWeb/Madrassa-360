/// Wave C security migration (083) shape tests — deep audit
/// 2026-12-13 Area 1 Mediums. Structural assertions only: the
/// SQL itself is pglast-validated and staging-verified (no live
/// DB in unit tests), but these pin the security-critical
/// clauses so a later edit cannot silently drop them.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final sql =
      File('supabase/migrations/083_wave_c_security.sql').readAsStringSync();

  group('083 SEC-M1/M2 central helpers', () {
    test('aal + must-change helpers exist and are not client-granted', () {
      expect(sql, contains('session_aal_satisfied'));
      expect(sql, contains('caller_must_change_password'));
      expect(
        sql,
        contains('REVOKE ALL ON FUNCTION public.session_aal_satisfied()'),
      );
      // Non-MFA users unaffected: only verified factors gate.
      expect(sql, contains("status = ''verified''"));
    });

    test('clear requires password change after flag set', () {
      expect(sql, contains('must_change_password_set_at'));
      expect(sql, contains('u.updated_at > COALESCE'));
    });

    test('065/066 oracle posture re-asserted, never granted', () {
      expect(
        sql,
        contains('REVOKE ALL ON FUNCTION public.user_is_tenant_admin'),
      );
      expect(sql, isNot(contains('GRANT EXECUTE ON FUNCTION public.user_')));
    });
  });

  group('083 certificates (SEC-M3/M4)', () {
    test('10-hex serial, verify rate limit, column guard', () {
      expect(sql, contains('substr(md5(gen_random_uuid()::text), 1, 10)'));
      expect(sql, contains("'certificate_verify:'"));
      expect(sql, contains('certificate_issuances_column_guard'));
      expect(sql, contains("OLD.status = 'active' AND NEW.status = 'revoked'"));
    });
  });

  group('083 announcements / storage / linkage', () {
    test('audience helper reads both target columns', () {
      expect(sql, contains('announcement_audience_allows'));
      expect(sql, contains('announcements.target_role'));
    });

    test('bucket limits exclude SVG, extension guard present', () {
      expect(sql, contains('file_size_limit = 5242880'));
      expect(sql, contains('file_size_limit = 2097152'));
      expect(sql, isNot(contains('image/svg')));
      expect(sql, contains(r"lower(name) ~ '\.(png|jpe?g|webp)$'"));
    });

    test('identity linkage guard on staff + students', () {
      expect(sql, contains("identity_linkage_guard('user_id')"));
      expect(sql, contains("identity_linkage_guard('parent_user_id')"));
    });
  });

  group('083 canteen / FKs / attribution / ledger', () {
    test('canteen idempotency key + unique index', () {
      expect(sql, contains('p_idempotency_key TEXT DEFAULT NULL'));
      expect(sql, contains('ux_canteen_sales_idempotency'));
    });

    test('067 composite FKs for all four tables', () {
      for (final t in [
        'hifz_daily_records',
        'student_hifz_progress',
        'namaz_daily_records',
        'tarbiyat_daily_records',
      ]) {
        expect(sql, contains(t), reason: t);
      }
      expect(sql, contains('_student_tenant_fk'));
    });

    test('attribution stamp with PIN exception documented', () {
      expect(sql, contains('stamp_attribution'));
      expect(sql, contains('teacher_pin_enabled'));
    });

    test('ledger stamp present', () {
      expect(sql, contains("'083_wave_c_security'"));
    });
  });
}
