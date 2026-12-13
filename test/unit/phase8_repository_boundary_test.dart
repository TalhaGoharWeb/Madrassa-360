// Phase 8 repository-boundary unit tests.
//
// Implementation files under test:
//   lib/data/repositories/hostel_repository.dart
//   lib/data/repositories/transport_repository.dart
//   lib/data/repositories/certificate_repository.dart
//   lib/core/errors/app_exceptions.dart (BackendUnavailableException)
//
// CONTRACT (Phase 8): with no backend tables provisioned, every
// repository method must throw [BackendUnavailableException] —
// never return fake rows, never silently succeed. Hostel (15b)
// and transport (15d) backends have since landed; their groups
// now pin the structural-error → Urdu mapping instead.
//
// REG-P2-026 (Wave 4 mop-up): the certificate issuance repository is
// gone — the history tab and its throwing calls were removed, so there
// is no UnavailableCertificateRepository group any more. Only the
// [CertificateType] map test remains for certificate_repository.dart.

import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/errors/app_exceptions.dart';
import 'package:madrasa_360/core/errors/module_error_mapper.dart';
import 'package:madrasa_360/data/repositories/certificate_repository.dart';
import 'package:madrasa_360/data/repositories/hostel_repository.dart';
import 'package:madrasa_360/data/repositories/transport_repository.dart';

void main() {
  group('BackendUnavailableException', () {
    test('is an AppException with the backend_unavailable code', () {
      const e = BackendUnavailableException();
      expect(e, isA<AppException>());
      expect(e.code, 'backend_unavailable');
    });

    test('Urdu message is honest and never a coming-soon promise', () {
      const e = BackendUnavailableException();
      expect(e.userMessageUr, isNotEmpty);
      expect(e.userMessageUr, isNot(contains('جلد')));
      expect(e.userMessageEn, isNot(contains('soon')));
    });
  });

  // Phase 15b: hostel backend landed (migration 076) — the
  // unavailable contract is gone; structural errors map to Urdu.
  // Wave D: dead copy-pasted mappers removed; the shared mapper +
  // per-module domain maps carry the same wording (and log).
  String hostelError(Object e) => sharedModuleErrorUrdu(e,
      tag: 'test/hostel', domainMessages: hostelDomainMessages);
  String transportError(Object e) => sharedModuleErrorUrdu(e,
      tag: 'test/transport',
      domainMessages: transportDomainMessages,
      permissionMessage: 'ٹرانسپورٹ کے انتظام کی اجازت نہیں ہے');

  group('hostel error mapping (15b, shared mapper)', () {
    test('capacity trigger maps to room-full message', () {
      expect(hostelError(Exception('hostel room is full (capacity 4)')),
          contains('بھرا ہوا'));
    });
    test('active-student unique maps clearly', () {
      expect(
          hostelError(
              Exception('duplicate key ux_hostel_alloc_active_student')),
          contains('پہلے سے کمرہ'));
    });
    test('unknown error is honest, never coming-soon', () {
      final m = hostelError(Exception('SocketException: network'));
      expect(m, contains('انٹرنیٹ'));
      expect(m, isNot(contains('جلد')));
    });
  });

  // Phase 15d: transport backend landed (migration 078) — the
  // unavailable contract is gone; structural errors map to Urdu.
  group('transport error mapping (15d, shared mapper)', () {
    test('capacity trigger maps to vehicle-full message', () {
      expect(transportError(Exception('transport route is full (capacity 20)')),
          contains('بھری ہوئی'));
    });
    test('active-rider unique maps clearly', () {
      expect(
          transportError(
              Exception('duplicate key ux_transport_student_active')),
          contains('پہلے سے راستہ'));
    });
    test('missing fees.create names the needed permission', () {
      expect(
          transportError(
              Exception('transport_charge: missing fees.create permission')),
          contains('فیس مقرر'));
    });
    test('unknown error is honest, never coming-soon', () {
      final m = transportError(Exception('SocketException: network'));
      expect(m, contains('انٹرنیٹ'));
      expect(m, isNot(contains('جلد')));
    });
  });

  group('CertificateType', () {
    test('maps 1:1 to real report ids', () {
      expect(CertificateType.character.reportId, 'character_certificate');
      expect(CertificateType.transfer.reportId, 'transfer_certificate');
      expect(CertificateType.character.labelUr, 'کردار سرٹیفکیٹ');
      expect(CertificateType.transfer.labelUr, 'منتقلی سرٹیفکیٹ');
    });
  });
}
