/// CODE-H2 error-mapping unit tests + CODE-H1 navigation decision.
///
/// What is real here:
///  * AppException.fromSupabase / ErrorBoundary.handleErrorSimple —
///    the mapping every fixed site now routes through — never returns
///    raw server/SQL/English text;
///  * backupReasonUrdu / backupNoteUrdu — machine reason codes from
///    the backup service render as honest Urdu, raw payloads (paths,
///    exception text after the colon) never leak;
///  * LicenseOperationException — message is safe Urdu, raw cause is
///    carried separately for the log;
///  * shouldNavigateToLoginOnAuthChange — the CODE-H1 transition
///    decision (only authenticated → not authenticated navigates).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/errors/app_exceptions.dart';
import 'package:madrasa_360/core/errors/error_boundary.dart';
import 'package:madrasa_360/data/repositories/license_repository.dart';
import 'package:madrasa_360/presentation/screens/admin/backup_screen.dart';
import 'package:madrasa_360/presentation/screens/auth/session_loss_navigator.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

bool _hasUrdu(String s) => RegExp(r'[؀-ۿ]').hasMatch(s);

void main() {
  group('AppException mapping never leaks raw text (CODE-H2)', () {
    test('Postgrest RLS denial maps to Urdu permission message', () {
      const raw = sb.PostgrestException(
        message: 'permission denied for table licenses',
        code: '42501',
        details: 'row-level security policy',
      );
      final msg = AppException.fromSupabase(raw).userMessage();
      expect(_hasUrdu(msg), isTrue);
      expect(msg, isNot(contains('permission denied')));
      expect(msg, isNot(contains('licenses')));
      expect(msg, isNot(contains('42501')));
    });

    test('Postgrest unknown code maps to generic Urdu database message', () {
      const raw = sb.PostgrestException(
        message: 'relation "tenant_subscriptions" does not exist',
        code: '42P01',
      );
      final msg = ErrorBoundary.handleErrorSimple(raw, StackTrace.current,
          tag: 'test/master-subscriptions');
      expect(_hasUrdu(msg), isTrue);
      expect(msg, isNot(contains('tenant_subscriptions')));
      expect(msg, isNot(contains('does not exist')));
    });

    test('socket failure maps to Urdu network message, no host text', () {
      const raw = SocketException('Failed host lookup: xyz.supabase.co');
      final msg = AppException.fromSupabase(raw).userMessage();
      expect(_hasUrdu(msg), isTrue);
      expect(msg, isNot(contains('supabase.co')));
      expect(msg, isNot(contains('Failed host')));
    });

    test('unclassified error maps to generic Urdu, never raw', () {
      final msg = ErrorBoundary.handleErrorSimple(
        StateError('Backup did not verify: checksum_mismatch at /data/x.db'),
        StackTrace.current,
        tag: 'test/backup',
      );
      expect(_hasUrdu(msg), isTrue);
      expect(msg, isNot(contains('checksum_mismatch')));
      expect(msg, isNot(contains('/data/')));
    });

    test('already-typed AppException passes through with its Urdu', () {
      const typed = DatabaseException(userMessageUr: 'ڈیٹا لوڈ نہیں ہو سکا۔');
      expect(AppException.fromSupabase(typed).userMessage(),
          'ڈیٹا لوڈ نہیں ہو سکا۔');
    });
  });

  group('backup reason/note Urdu mapping (CODE-H2)', () {
    test('known codes render Urdu without the code', () {
      for (final code in [
        'file_not_found',
        'file_too_small:42',
        'not_a_sqlite_file',
        'manifest_missing',
        'manifest_incomplete:tenant_id,data_sha256',
        'manifest_tenant_missing',
        'manifest_checksum_missing',
        'schema_mismatch:backup=3,app=5',
        'table_missing_in_file:students',
        'row_count_mismatch:students:manifest=10,actual=9',
        'checksum_mismatch',
      ]) {
        final msg = backupReasonUrdu(code);
        expect(_hasUrdu(msg), isTrue, reason: code);
        expect(msg, isNot(contains(code.split(':').first)), reason: code);
        expect(msg, isNot(contains('students')), reason: code);
      }
    });

    test('open_failed never leaks the raw exception after the colon', () {
      final msg = backupReasonUrdu(
          'open_failed:SqliteException(14): unable to open /data/secret.db');
      expect(_hasUrdu(msg), isTrue);
      expect(msg, isNot(contains('SqliteException')));
      expect(msg, isNot(contains('/data/')));
    });

    test('unknown code stays honest and generic', () {
      final msg = backupReasonUrdu('some_future_code:detail');
      expect(_hasUrdu(msg), isTrue);
      expect(msg, isNot(contains('some_future_code')));
    });

    test('note mapping: unverified codes and unreadable', () {
      final note = backupNoteUrdu('unverified: checksum_mismatch; '
          'open_failed:SqliteException at /data/x.db');
      expect(_hasUrdu(note), isTrue);
      expect(note, isNot(contains('checksum_mismatch')));
      expect(note, isNot(contains('/data/')));
      expect(_hasUrdu(backupNoteUrdu('unreadable')), isTrue);
      expect(backupNoteUrdu('unreadable'), isNot(contains('unreadable')));
    });
  });

  group('LicenseOperationException (CODE-H2)', () {
    test('message is safe Urdu; raw cause is separate, not embedded', () {
      const raw = sb.PostgrestException(
          message: 'permission denied for table licenses', code: '42501');
      const ex = LicenseOperationException(
        'لائسنس منسوخ نہیں ہو سکا — انٹرنیٹ چیک کر کے دوبارہ کوشش کریں۔',
        cause: raw,
      );
      expect(_hasUrdu(ex.message), isTrue);
      expect(ex.message, isNot(contains('permission denied')));
      expect(ex.toString(), isNot(contains('permission denied')));
      expect(ex.cause, same(raw));
    });
  });

  group('shouldNavigateToLoginOnAuthChange (CODE-H1)', () {
    const user = AppUser(
      id: 'u1',
      email: 'a@test.local',
      name: 'ٹیسٹ',
      role: UserRole.teacher,
    );
    final authed = AuthState.authenticated(user, const {});

    test('authenticated → unauthenticated navigates (logout/expiry)', () {
      expect(
        shouldNavigateToLoginOnAuthChange(authed, AuthState.unauthenticated()),
        isTrue,
      );
      expect(
        shouldNavigateToLoginOnAuthChange(authed, AuthState.error('x')),
        isTrue,
      );
    });

    test('initial signed-out state does not navigate', () {
      expect(
        shouldNavigateToLoginOnAuthChange(
            AuthState.initial(), AuthState.unauthenticated()),
        isFalse,
      );
      expect(
        shouldNavigateToLoginOnAuthChange(null, AuthState.unauthenticated()),
        isFalse,
      );
    });

    test('staying authenticated does not navigate (tenant switch etc.)', () {
      expect(shouldNavigateToLoginOnAuthChange(authed, authed), isFalse);
      expect(
        shouldNavigateToLoginOnAuthChange(AuthState.unauthenticated(), authed),
        isFalse,
      );
    });
  });
}
