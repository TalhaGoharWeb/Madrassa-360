/// Unit tests for the Master Admin "Functions" health-probe mapping.
///
/// Implementation file under test:
///   lib/presentation/screens/master_admin/functions_health.dart
///   ([mapProvisionTenantProbe])
///
/// What is real here: the pure function the dashboard calls after probing
/// `provision-tenant` with a deliberately invalid payload. A 4xx from the
/// function proves it is deployed and answering (the probe payload is
/// invalid by design), so 400/401/403/422 must map to "reachable,
/// unverified" (warning) — the pre-fix code only special-cased 404 and
/// mapped every other error to Unknown, which is what the phone check
/// caught (Functions tile stuck on Unknown while provision-tenant v3
/// was live and answering 400).

import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/presentation/screens/master_admin/functions_health.dart';
import 'package:madrasa_360/presentation/screens/master_admin/widgets/ma_widgets.dart';

void main() {
  group('mapProvisionTenantProbe', () {
    test('2xx success is reachable, unverified (warning, never green)', () {
      final mapped = mapProvisionTenantProbe(httpStatus: 200);
      expect(mapped.status, MaHealth.warning);
      expect(mapped.detail, contains('HTTP 200'));
      expect(mapped.detail, contains('reachable, unverified'));
    });

    test('400 validation rejection proves the function is deployed', () {
      final mapped = mapProvisionTenantProbe(httpStatus: 400);
      expect(mapped.status, MaHealth.warning);
      expect(mapped.detail, contains('HTTP 400'));
      expect(mapped.detail, contains('reachable, unverified'));
    });

    test('401/403/422 rejections are reachable too', () {
      for (final status in [401, 403, 422]) {
        final mapped = mapProvisionTenantProbe(httpStatus: status);
        expect(mapped.status, MaHealth.warning,
            reason: 'HTTP $status should be reachable, unverified');
        expect(mapped.detail, contains('HTTP $status'));
      }
    });

    test('5xx from the function itself is reachable (degraded), not unknown',
        () {
      final mapped = mapProvisionTenantProbe(httpStatus: 500);
      expect(mapped.status, MaHealth.warning);
      expect(mapped.detail, contains('HTTP 500'));
    });

    test('404 means not deployed (unknown)', () {
      final mapped = mapProvisionTenantProbe(httpStatus: 404);
      expect(mapped.status, MaHealth.unknown);
      expect(mapped.detail, 'provision-tenant not deployed (404)');
    });

    test('no response (null) is unknown with no detail for the caller', () {
      final mapped = mapProvisionTenantProbe(httpStatus: null);
      expect(mapped.status, MaHealth.unknown);
      expect(mapped.detail, isNull);
    });

    test('status 0 (fetch failure convention) is unknown with no detail', () {
      final mapped = mapProvisionTenantProbe(httpStatus: 0);
      expect(mapped.status, MaHealth.unknown);
      expect(mapped.detail, isNull);
    });
  });
}
