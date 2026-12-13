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
  group('Phase 8 provider honesty', () {
    test('hostel load() lands in backendUnavailable with no backend', () async {
      final c = _container();
      await c.read(hostelProvider.notifier).load();
      final s = c.read(hostelProvider);
      expect(s.backendUnavailable, isTrue);
      expect(s.error, isNotNull);
    });

    test('hostel writes fail honestly — never fake success', () async {
      final c = _container();
      final ok = await c.read(hostelProvider.notifier).saveBuilding(
            const HostelBuilding(id: 'b1', tenantId: 't1', name: 'بلاک اے'),
          );
      expect(ok, isFalse);
      expect(c.read(hostelProvider).error, isNotNull);
      expect(c.read(hostelProvider).error, isNot(contains('جلد')));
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
    test('hostel destination no longer ships (REG-P1-006)', () {
      expect(findDestination('hostel'), isNull);
      expect(
        kAllDestinations.map((d) => d.id),
        isNot(contains('hostel')),
      );
    });

    test('transport destination no longer ships (REG-P1-007)', () {
      expect(findDestination('transport'), isNull);
      expect(
        kAllDestinations.map((d) => d.id),
        isNot(contains('transport')),
      );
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
