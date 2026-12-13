// Phase 8 repository-boundary unit tests.
//
// Implementation files under test:
//   lib/data/repositories/hostel_repository.dart
//   lib/data/repositories/transport_repository.dart
//   lib/data/repositories/certificate_repository.dart
//   lib/core/errors/app_exceptions.dart (BackendUnavailableException)
//
// CONTRACT: with no backend tables provisioned, every repository method
// must throw [BackendUnavailableException] — never return fake rows,
// never silently succeed. The UI renders its honest unavailable state
// off this exact signal.
//
// REG-P2-026 (Wave 4 mop-up): the certificate issuance repository is
// gone — the history tab and its throwing calls were removed, so there
// is no UnavailableCertificateRepository group any more. Only the
// [CertificateType] map test remains for certificate_repository.dart.

import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/errors/app_exceptions.dart';
import 'package:madrasa_360/data/repositories/certificate_repository.dart';
import 'package:madrasa_360/data/repositories/hostel_repository.dart';
import 'package:madrasa_360/data/repositories/transport_repository.dart';

const _tenant = 't1';

TransportVehicle _vehicle() => const TransportVehicle(
      id: 'v1',
      tenantId: _tenant,
      plateNumber: 'LHR-1',
      vehicleType: 'بس',
    );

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
  group('hostelErrorUrdu (15b)', () {
    test('capacity trigger maps to room-full message', () {
      expect(hostelErrorUrdu(Exception('hostel room is full (capacity 4)')),
          contains('بھرا ہوا'));
    });
    test('active-student unique maps clearly', () {
      expect(
          hostelErrorUrdu(
              Exception('duplicate key ux_hostel_alloc_active_student')),
          contains('پہلے سے کمرہ'));
    });
    test('unknown error is honest, never coming-soon', () {
      final m = hostelErrorUrdu(Exception('network'));
      expect(m, contains('انٹرنیٹ'));
      expect(m, isNot(contains('جلد')));
    });
  });

  group('UnavailableTransportRepository', () {
    const repo = UnavailableTransportRepository();

    test('every read throws BackendUnavailableException', () {
      expect(() => repo.vehicles(_tenant),
          throwsA(isA<BackendUnavailableException>()));
      expect(() => repo.vehicleById('v1', _tenant),
          throwsA(isA<BackendUnavailableException>()));
      expect(() => repo.drivers(_tenant),
          throwsA(isA<BackendUnavailableException>()));
      expect(() => repo.driverById('d1', _tenant),
          throwsA(isA<BackendUnavailableException>()));
      expect(() => repo.routes(_tenant),
          throwsA(isA<BackendUnavailableException>()));
      expect(() => repo.routeById('r1', _tenant),
          throwsA(isA<BackendUnavailableException>()));
      expect(() => repo.stops('r1', _tenant),
          throwsA(isA<BackendUnavailableException>()));
      expect(() => repo.assignments(_tenant),
          throwsA(isA<BackendUnavailableException>()));
      expect(() => repo.summary(_tenant),
          throwsA(isA<BackendUnavailableException>()));
    });

    test('every write throws BackendUnavailableException (no fake success)',
        () {
      expect(() => repo.saveVehicle(_vehicle()),
          throwsA(isA<BackendUnavailableException>()));
      expect(() => repo.deleteVehicle('v1', _tenant),
          throwsA(isA<BackendUnavailableException>()));
      expect(
          () => repo.saveDriver(const TransportDriver(
              id: 'd1', tenantId: _tenant, name: 'ڈرائیور')),
          throwsA(isA<BackendUnavailableException>()));
      expect(() => repo.deleteDriver('d1', _tenant),
          throwsA(isA<BackendUnavailableException>()));
      expect(
          () => repo.saveRoute(
              const TransportRoute(id: 'r1', tenantId: _tenant, name: 'روٹ')),
          throwsA(isA<BackendUnavailableException>()));
      expect(() => repo.deleteRoute('r1', _tenant),
          throwsA(isA<BackendUnavailableException>()));
      expect(
          () => repo.saveStop(const TransportStop(
              id: 'st1', tenantId: _tenant, routeId: 'r1', name: 'اسٹاپ')),
          throwsA(isA<BackendUnavailableException>()));
      expect(() => repo.deleteStop('st1', _tenant),
          throwsA(isA<BackendUnavailableException>()));
      expect(
          () => repo.saveAssignment(const TransportAssignment(
              id: 'a1', tenantId: _tenant, vehicleId: 'v1', routeId: 'r1')),
          throwsA(isA<BackendUnavailableException>()));
      expect(() => repo.deleteAssignment('a1', _tenant),
          throwsA(isA<BackendUnavailableException>()));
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
