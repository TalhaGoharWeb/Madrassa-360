// Wave 4 mop-up (W4M) — REG-P2-006 retry UI.
//
// Implementation files under test:
//   lib/presentation/screens/common/announcements_screen.dart
//   lib/providers/announcement_provider.dart (load() error state + retry)
//
// A failed load used to render as the empty state («کوئی اعلان نہیں») as
// if there were no announcements. The screen now shows the provider's
// error with a retry button that re-calls load().
//
// Fakes: [FakeAuthRepository] overrides [authRepositoryProvider];
// [currentTenantIdProvider] is overridden to null so load() takes its
// no-tenant early return (no Supabase client is ever constructed for a
// query). Supabase is initialized to a dummy URL only so
// `SupabaseService.client` exists for the notifier constructor.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/presentation/screens/common/announcements_screen.dart';
import 'package:madrasa_360/providers/announcement_provider.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'fake_auth_repository.dart';

const _loadError = 'اعلانات لوڈ نہیں ہو سکے۔ دوبارہ کوشش کریں۔';

/// Counts load() calls so the test proves the retry button re-calls it.
class _CountingNotifier extends AnnouncementNotifier {
  _CountingNotifier(super.ref);

  int loads = 0;

  @override
  Future<void> load({String? madrasaId}) async {
    loads++;
    await super.load(madrasaId: madrasaId);
  }
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'http://127.0.0.1:54321',
      publishableKey: 'widget-test-anon-key',
    );
  });

  late FakeAuthRepository fakeAuth;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    fakeAuth = FakeAuthRepository();
  });

  tearDown(() => fakeAuth.dispose());

  Future<void> pumpAnnouncements(
    WidgetTester tester, {
    AnnouncementNotifier Function(Ref ref)? notifierOverride,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authRepositoryProvider.overrideWithValue(fakeAuth),
          currentTenantIdProvider.overrideWithValue(null),
          if (notifierOverride != null)
            announcementProvider.overrideWith(notifierOverride),
        ],
        child: const MaterialApp(home: AnnouncementsScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('REG-P2-006 announcements retry', () {
    testWidgets('load failure shows the error with a retry button',
        (tester) async {
      late _CountingNotifier notifier;
      await pumpAnnouncements(
        tester,
        notifierOverride: (ref) {
          notifier = _CountingNotifier(ref);
          notifier.state = const AnnouncementState(error: _loadError);
          return notifier;
        },
      );

      // initState triggers one load; the error survives it (no tenant).
      expect(notifier.loads, 1);
      expect(find.text(_loadError), findsOneWidget);
      expect(find.text('کوئی اعلان نہیں'), findsNothing);
      expect(find.text('دوبارہ کوشش کریں'), findsOneWidget);

      await tester.tap(find.text('دوبارہ کوشش کریں'));
      await tester.pumpAndSettle();

      // The retry re-called load().
      expect(notifier.loads, 2);
      expect(find.text(_loadError), findsOneWidget);
    });

    testWidgets('empty list without an error still shows the empty state',
        (tester) async {
      await pumpAnnouncements(tester);

      expect(find.text('کوئی اعلان نہیں'), findsOneWidget);
      expect(find.text('کچھ غلط ہو گیا'), findsNothing);
      expect(find.text('دوبارہ کوشش کریں'), findsNothing);
    });
  });
}
