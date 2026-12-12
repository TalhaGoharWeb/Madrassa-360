/// Phase 12 — detailed PC (Windows desktop) audit regressions.
///
/// Covers the Dart-side fixes: window-close exit confirmation
/// (ExitConfirmation latch shared by Android back + Windows X/Alt+F4),
/// Enter-submits-auth-forms, desktop scrollbar theme, title-bar
/// brightness channel dedupe, content max-width at 1920x1080, and
/// desktop pumps (light + dark, 1.3x text scale) without overflow.
///
/// Honest limit: layout/behaviour proofs in the test harness. The
/// Windows compile/installer proof is the build-windows.yaml CI run;
/// running the GUI needs the user's PC.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/design/m360_page.dart';
import 'package:madrasa_360/core/platform/exit_confirmation.dart';
import 'package:madrasa_360/core/platform/window_chrome.dart';
import 'package:madrasa_360/core/services/role_service.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/presentation/screens/auth/login_screen.dart';
import 'package:madrasa_360/presentation/screens/common/profile_screen.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/tenant_branding_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'fake_auth_repository.dart';

class _TestAssetBundle extends CachingAssetBundle {
  static final ByteData _pixels = ByteData.view(base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
  ).buffer);

  @override
  Future<ByteData> load(String key) async => _pixels;

  @override
  Future<String> loadString(String key, {bool cache = true}) =>
      Future.value('');
}

Future<void> _loadRealFonts() async {
  for (final (family, asset) in [
    ('NafeesNastaleeq', 'assets/fonts/NafeesNastaleeq.ttf'),
    ('NotoNaskhArabic', 'assets/fonts/NotoNaskhArabic-Regular.ttf'),
    ('NotoNaskhArabic', 'assets/fonts/NotoNaskhArabic-Bold.ttf'),
  ]) {
    final loader = FontLoader(family);
    loader.addFont(rootBundle.load(asset));
    await loader.load();
  }
}

void _view(WidgetTester tester, Size size, {double textScale = 1.0}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

Widget _profileApp(ThemeData theme) {
  return ProviderScope(
    overrides: [
      currentTenantIdProvider.overrideWithValue('tenant-test'),
      userPermissionsProvider.overrideWithValue(const {'roles.assign'}),
      currentUserProvider.overrideWithValue(const AppUser(
        id: 'u1',
        email: 'demo_accountant@madrassa360.pk',
        name: 'محمد نواز',
        phone: '0300-0000004',
        role: UserRole.teacher,
      )),
      activeRoleKeysProvider.overrideWithValue(const ['accountant']),
      tenantBrandingProvider
          .overrideWith((ref) => Future.value(TenantBranding.fallback())),
    ],
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: theme,
      home: const Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(body: ProfileScreen()),
      ),
    ),
  );
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await _loadRealFonts();
    await Supabase.initialize(
      url: 'http://127.0.0.1:54321',
      publishableKey: 'widget-test-anon-key',
    );
  });

  setUp(() {
    ExitConfirmation.resetForTest();
    WindowChrome.resetForTest();
  });

  group('exit confirmation (window close / Android back share one latch)', () {
    Future<BuildContext> pumpHost(WidgetTester tester) async {
      late BuildContext hostContext;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Builder(
              builder: (context) {
                hostContext = context;
                return const Scaffold(body: SizedBox.expand());
              },
            ),
          ),
        ),
      );
      return hostContext;
    }

    testWidgets('cancel keeps the app open and does not latch', (tester) async {
      final context = await pumpHost(tester);
      final future = ExitConfirmation.handleExitRequest(context);
      await tester.pumpAndSettle();
      expect(find.text('ایپ بند کریں؟'), findsOneWidget);
      await tester.tap(find.text('منسوخ کریں'));
      await tester.pumpAndSettle();
      expect(await future, AppExitResponse.cancel);
      expect(ExitConfirmation.confirmed, isFalse);
    });

    testWidgets('confirm exits and latches (no second dialog on re-entry)',
        (tester) async {
      final context = await pumpHost(tester);
      final future = ExitConfirmation.handleExitRequest(context);
      await tester.pumpAndSettle();
      await tester.tap(find.text('ہاں، بند کریں'));
      await tester.pumpAndSettle();
      expect(await future, AppExitResponse.exit);
      expect(ExitConfirmation.confirmed, isTrue);

      // The platform exit request that follows SystemNavigator.pop()
      // must be honoured immediately, without asking again.
      expect(await ExitConfirmation.handleExitRequest(context),
          AppExitResponse.exit);
      await tester.pumpAndSettle();
      expect(find.text('ایپ بند کریں؟'), findsNothing);
    });

    testWidgets('double request while asking stacks no second dialog',
        (tester) async {
      final context = await pumpHost(tester);
      final first = ExitConfirmation.confirm(context);
      final second = ExitConfirmation.confirm(context);
      await tester.pumpAndSettle();
      expect(find.text('ایپ بند کریں؟'), findsOneWidget);
      expect(await second, isFalse);
      await tester.tap(find.text('منسوخ کریں'));
      await tester.pumpAndSettle();
      expect(await first, isFalse);
    });

    testWidgets('no context never traps the user', (tester) async {
      expect(
          await ExitConfirmation.handleExitRequest(null), AppExitResponse.exit);
    });
  });

  testWidgets('login: Enter in the password field submits', (tester) async {
    _view(tester, const Size(1280, 800));
    final fakeAuth = FakeAuthRepository();
    addTearDown(fakeAuth.dispose);
    String? signedInEmail;
    fakeAuth.signInHandler = (email, password) async {
      signedInEmail = email;
      throw Exception('stop here');
    };
    await tester.pumpWidget(
      ProviderScope(
        overrides: [authRepositoryProvider.overrideWithValue(fakeAuth)],
        child: DefaultAssetBundle(
          bundle: _TestAssetBundle(),
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.lightTheme,
            home: const Directionality(
              textDirection: TextDirection.rtl,
              child: LoginScreen(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final emailField =
        find.widgetWithText(TextFormField, 'اپنا ای میل درج کریں');
    final passwordField =
        find.widgetWithText(TextFormField, 'اپنا پاس ورڈ درج کریں');
    // Email field advances (next), password field submits (done).
    TextInputAction? actionOf(Finder field) => tester
        .widget<EditableText>(
            find.descendant(of: field, matching: find.byType(EditableText)))
        .textInputAction;
    expect(actionOf(emailField), TextInputAction.next);
    expect(actionOf(passwordField), TextInputAction.done);

    await tester.enterText(emailField, 'demo@madrassa360.pk');
    await tester.enterText(passwordField, 'password123');
    await tester.tap(passwordField);
    await tester.pumpAndSettle();
    // On Windows, pressing Enter in a single-line field with
    // textInputAction.done arrives as the text-input "done" action.
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(signedInEmail, 'demo@madrassa360.pk');
  });

  group('scrollbar theme', () {
    test('desktop: always-visible grabbable thumb, both themes', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      for (final theme in [AppTheme.lightTheme, AppTheme.darkTheme]) {
        final bar = theme.scrollbarTheme;
        expect(bar.thumbVisibility?.resolve({}), isTrue);
        expect(bar.trackVisibility?.resolve({}), isTrue);
        expect(bar.thickness?.resolve({}), 10);
        expect(bar.interactive, isTrue);
      }
    });

    test('phone: thumb stays transient (unchanged behaviour)', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      for (final theme in [AppTheme.lightTheme, AppTheme.darkTheme]) {
        expect(theme.scrollbarTheme.thumbVisibility?.resolve({}), isFalse);
      }
    });
  });

  test('window chrome channel: windows-only, deduped', () async {
    final calls = <Object?>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('madrassa360/window'),
      (call) async {
        calls.add(call.arguments);
        return null;
      },
    );
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('madrassa360/window'), null);
      debugDefaultTargetPlatformOverride = null;
    });

    // Android: never touches the channel.
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    WindowChrome.syncTitleBarDark(true);
    await Future<void>.delayed(Duration.zero);
    expect(calls, isEmpty);

    // Windows: first sync sends, repeat is deduped, flip sends again.
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    WindowChrome.syncTitleBarDark(true);
    WindowChrome.syncTitleBarDark(true);
    WindowChrome.syncTitleBarDark(false);
    await Future<void>.delayed(Duration.zero);
    expect(calls, [true, false]);
  });

  testWidgets('content is capped at 1200 and centered at 1920x1080',
      (tester) async {
    _view(tester, const Size(1920, 1080));
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme,
        home: const Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: PageContainer(
              header: PageHeader(title: 'طلبہ کی فہرست'),
              child: SizedBox(
                key: Key('content'),
                height: 200,
                child: ColoredBox(color: Colors.teal),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final rect = tester.getRect(find.byKey(const Key('content')));
    expect(rect.width, lessThanOrEqualTo(1200));
    // Centered: equal gutters on both sides.
    expect(rect.left, closeTo(1920 - rect.right, 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('profile fits 1920x1080 light and dark', (tester) async {
    _view(tester, const Size(1920, 1080));
    await tester.pumpWidget(_profileApp(AppTheme.lightTheme));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(_profileApp(AppTheme.darkTheme));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('profile fits 1280x800 dark at 1.3x text scale', (tester) async {
    _view(tester, const Size(1280, 800), textScale: 1.3);
    await tester.pumpWidget(_profileApp(AppTheme.darkTheme));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  test('main.dart wires window-close confirmation + desktop selection', () {
    // Source pin (same practice as the font audit): the lifecycle
    // listener and SelectionArea live in the app root, which widget
    // tests cannot pump without the full bootstrap.
    final main = File('lib/main.dart').readAsStringSync();
    expect(main, contains('onExitRequested'));
    expect(main, contains('ExitConfirmation.handleExitRequest'));
    expect(main, contains('SelectionArea'));
    expect(main, contains('WindowChrome.syncTitleBarDark'));
  });
}
