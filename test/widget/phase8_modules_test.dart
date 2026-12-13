// Phase 8 module widget tests.
//
// Widgets under test:
//   lib/presentation/screens/certificates/certificates_screen.dart
//   lib/presentation/shell/nav_destinations.dart (IA wiring)
//   lib/providers/hostel_provider.dart (honest unavailable state)
//
// Wave 4 (REG-P1-006/007): the hostel and transport hub screens were
// REMOVED — no hostel/transport tables exist, so the modules no longer
// ship in navigation. The repositories + providers stay as the documented
// backend-pending contract, so the provider-honesty tests below still
// apply; the widget/nav tests that mounted the deleted screens are
// replaced by assertions that the destinations no longer exist.
//
// The providers read the isolated repository interfaces whose current
// implementations throw [BackendUnavailableException]; the tests assert
// the UI renders the honest backend-unavailable copy — never a
// "coming soon" placeholder, never invented rows.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_permissions.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/data/models/hostel.dart';
import 'package:madrasa_360/data/repositories/hostel_repository.dart';
import 'package:madrasa_360/presentation/screens/certificates/certificates_screen.dart';
import 'package:madrasa_360/presentation/shell/nav_destinations.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/hostel_provider.dart';

ProviderContainer _container({Set<String> permissions = const {}}) {
  final c = ProviderContainer(overrides: [
    currentTenantIdProvider.overrideWithValue('t1'),
    userPermissionsProvider.overrideWithValue(permissions),
  ]);
  addTearDown(c.dispose);
  return c;
}

Future<void> _pump(
  WidgetTester tester,
  ProviderContainer c,
  Widget child,
) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: c,
      child: MaterialApp(home: Scaffold(body: child)),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  // Phase 15b: hostel backend landed — provider serves real rooms
  // through the repository seam; no unavailable state any more.
  group('Phase 15b hostel provider', () {
    test('rooms provider returns occupancy from repository', () async {
      final c = ProviderContainer(overrides: [
        currentTenantIdProvider.overrideWithValue('t1'),
        hostelRepositoryProvider.overrideWithValue(_FakeHostelRepo()),
      ]);
      addTearDown(c.dispose);
      final rooms = await c.read(hostelRoomsProvider.future);
      expect(rooms, hasLength(1));
      expect(rooms.single.occupied, 1);
      expect(rooms.single.free, 3);
    });
  });

  group('Phase 8 honest unavailable states', () {
    testWidgets('certificates screen has no history tab (REG-P2-026)',
        (tester) async {
      await _pump(
        tester,
        _container(permissions: {
          AppPermissions.viewCertificates,
          AppPermissions.issueCertificates,
        }),
        const CertificatesScreen(),
      );
      // Issue form renders directly: document type picker first
      // (admission documents lead since phase 14d).
      expect(find.text('داخلہ فارم'), findsWidgets);
      expect(find.text('خالی داخلہ فارم'), findsOneWidget);
      // No history tab exists any more — the throwing history calls
      // were removed, not left behind an unavailable state.
      expect(find.text('سند جاری کریں'), findsNothing);
      expect(find.text('جاری شدہ اسناد'), findsNothing);
      expect(find.text('اجراء کا ریکارڈ دستیاب نہیں'), findsNothing);
      expect(find.textContaining('جلد'), findsNothing);
    });
  });

  group('Phase 8 navigation wiring', () {
    test('hostel destination ships since Phase 15b (076)', () {
      final d = findDestination('hostel');
      expect(d, isNotNull);
      expect(d!.requiredPermissions, contains(AppPermissions.rollcallHostel));
    });

    // REG-P1-007 removed the transport destination while it had no
    // backend; Phase 15d (migration 078) landed the real module,
    // so the destination ships again, permission-gated.
    test('transport destination ships gated (15d)', () {
      final d = findDestination('transport');
      expect(d, isNotNull);
      expect(d!.requiredPermissions, contains(AppPermissions.viewTransport));
      expect(d.requiredPermissions, contains(AppPermissions.manageTransport));
      for (final id in ['masjid', 'canteen', 'meetings', 'alumni']) {
        expect(findDestination(id), isNotNull, reason: id);
      }
    });

    test('certificates destination builds the real screen', () {
      final d = findDestination('certificates')!;
      expect(
        d.requiredPermissions,
        contains(AppPermissions.issueCertificates),
      );
    });

    testWidgets('certificates builder renders CertificatesScreen',
        (tester) async {
      final d = findDestination('certificates')!;
      await _pump(
        tester,
        _container(permissions: {AppPermissions.viewCertificates}),
        Builder(builder: d.builder),
      );
      expect(find.byType(CertificatesScreen), findsOneWidget);
    });
  });
}

class _FakeHostelRepo implements IHostelRepository {
  @override
  Future<List<HostelRoom>> listRooms({required String tenantId}) async =>
      const [
        HostelRoom(id: 'r1', tenantId: 't1', name: 'کمرہ 1', capacity: 4),
      ];
  @override
  Future<List<HostelAllocation>> activeAllocations(
          {required String tenantId}) async =>
      [
        HostelAllocation(
          id: 'a1',
          tenantId: 't1',
          roomId: 'r1',
          studentId: 's1',
          allocatedOn: DateTime(2026, 1, 1),
        ),
      ];
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}
