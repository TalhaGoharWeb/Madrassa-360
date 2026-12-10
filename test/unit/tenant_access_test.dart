// Unit tests for the `check_tenant_access` payload model (REG-P2-016).
//
// Implementation file under test:
//   lib/data/repositories/auth_repository.dart (TenantAccess.fromJson)
//
// The RPC (migrations 038/049) returns jsonb:
//   {allowed, reason, suspension_reason, admin_message, expires_at}
// with reason in {ok, suspended, expired, not_found, forbidden}; non-members
// get allowed:false + reason 'forbidden' with NULL details.

import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/data/repositories/auth_repository.dart';

void main() {
  group('TenantAccess.fromJson', () {
    test('parses an allowed tenant', () {
      final access = TenantAccess.fromJson({
        'allowed': true,
        'reason': 'ok',
        'suspension_reason': null,
        'admin_message': null,
        'expires_at': '2027-01-01T00:00:00+00:00',
      });

      expect(access.allowed, isTrue);
      expect(access.reason, 'ok');
      expect(access.isSuspended, isFalse);
      expect(access.isExpired, isFalse);
      expect(access.expiresAt, DateTime.parse('2027-01-01T00:00:00+00:00'));
    });

    test('parses a suspended tenant with reason, message and expiry', () {
      final access = TenantAccess.fromJson({
        'allowed': false,
        'reason': 'suspended',
        'suspension_reason': 'فیس عدم ادائیگی',
        'admin_message': 'براہ کرم منتظم سے رابطہ کریں',
        'expires_at': '2026-12-31T00:00:00+00:00',
      });

      expect(access.allowed, isFalse);
      expect(access.isSuspended, isTrue);
      expect(access.isExpired, isFalse);
      expect(access.suspensionReason, 'فیس عدم ادائیگی');
      expect(access.adminMessage, 'براہ کرم منتظم سے رابطہ کریں');
      expect(access.expiresAt, DateTime.parse('2026-12-31T00:00:00+00:00'));
    });

    test('parses an expired tenant', () {
      final access = TenantAccess.fromJson({
        'allowed': false,
        'reason': 'expired',
        'suspension_reason': null,
        'admin_message': 'مدت ختم',
        'expires_at': '2026-01-01T00:00:00+00:00',
      });

      expect(access.isExpired, isTrue);
      expect(access.isSuspended, isFalse);
      expect(access.adminMessage, 'مدت ختم');
    });

    test('parses a forbidden (non-member) answer with null details', () {
      final access = TenantAccess.fromJson({
        'allowed': false,
        'reason': 'forbidden',
        'suspension_reason': null,
        'admin_message': null,
        'expires_at': null,
      });

      expect(access.allowed, isFalse);
      expect(access.reason, 'forbidden');
      expect(access.isSuspended, isFalse);
      expect(access.isExpired, isFalse);
      expect(access.suspensionReason, isNull);
      expect(access.expiresAt, isNull);
    });

    test('fails closed on a missing allowed flag', () {
      final access = TenantAccess.fromJson({'reason': 'suspended'});

      expect(access.allowed, isFalse);
      expect(access.isSuspended, isTrue);
    });

    test('ignores an unparsable expires_at instead of throwing', () {
      final access = TenantAccess.fromJson({
        'allowed': false,
        'reason': 'suspended',
        'suspension_reason': 'x',
        'admin_message': null,
        'expires_at': 'not-a-date',
      });

      expect(access.expiresAt, isNull);
      expect(access.isSuspended, isTrue);
    });
  });
}
