// Web phase — /auth/callback routing decisions.
//
// On web, supabase_flutter exchanges the PKCE code during
// Supabase.initialize() (before runApp), so the PASSWORD_RECOVERY
// event fires before AuthNotifier can hear it. AuthCallbackScreen
// decides from settled facts instead: parameters captured from the
// initial URL + whether a session exists. These tests pin that
// decision table and the parameter parser, plus the screen's three
// outcomes (recovery flag set, honest Urdu error, plain go-home).

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:madrasa_360/main.dart';
import 'package:madrasa_360/providers/auth_provider.dart';

void main() {
  group('parseAuthCallbackParams', () {
    test('PKCE code in query', () {
      final p = parseAuthCallbackParams(
        Uri.parse('https://app.madrassa360.com/auth/callback?code=abc'),
      );
      expect(p.hadCode, isTrue);
      expect(p.hadError, isFalse);
    });

    test('implicit tokens in fragment count as a code', () {
      final p = parseAuthCallbackParams(
        Uri.parse(
          'https://app.madrassa360.com/auth/callback'
          '#access_token=x&refresh_token=y&type=recovery',
        ),
      );
      expect(p.hadCode, isTrue);
      expect(p.hadError, isFalse);
    });

    test('error redirect', () {
      final p = parseAuthCallbackParams(
        Uri.parse(
          'https://app.madrassa360.com/auth/callback'
          '?error=access_denied&error_code=otp_expired'
          '&error_description=Email+link+is+invalid+or+has+expired',
        ),
      );
      expect(p.hadCode, isFalse);
      expect(p.hadError, isTrue);
    });

    test('plain visit, no parameters', () {
      final p = parseAuthCallbackParams(
        Uri.parse('https://app.madrassa360.com/auth/callback'),
      );
      expect(p.hadCode, isFalse);
      expect(p.hadError, isFalse);
    });
  });

  group('resolveAuthCallback', () {
    const code = AuthCallbackParams(hadCode: true, hadError: false);
    const error = AuthCallbackParams(hadCode: false, hadError: true);
    const none = AuthCallbackParams.none;

    test('code + session = recovery', () {
      expect(
        resolveAuthCallback(params: code, hasSession: true),
        AuthCallbackOutcome.recovery,
      );
    });

    test('code without session = failed link (expired / other browser)', () {
      expect(
        resolveAuthCallback(params: code, hasSession: false),
        AuthCallbackOutcome.linkFailed,
      );
    });

    test('error redirect = failed link even with a session', () {
      expect(
        resolveAuthCallback(params: error, hasSession: true),
        AuthCallbackOutcome.linkFailed,
      );
      expect(
        resolveAuthCallback(params: error, hasSession: false),
        AuthCallbackOutcome.linkFailed,
      );
    });

    test('no parameters = go home regardless of session', () {
      expect(
        resolveAuthCallback(params: none, hasSession: true),
        AuthCallbackOutcome.goHome,
      );
      expect(
        resolveAuthCallback(params: none, hasSession: false),
        AuthCallbackOutcome.goHome,
      );
    });
  });

  group('AuthCallbackScreen', () {
    Future<ProviderContainer> pumpCallback(
      WidgetTester tester, {
      required AuthCallbackParams params,
      required bool hasSession,
    }) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            routes: {
              '/': (_) => const Scaffold(body: Text('HOME')),
              AuthCallbackScreen.routeName: (_) => AuthCallbackScreen(
                    params: params,
                    hasSessionOverride: hasSession,
                  ),
            },
            initialRoute: AuthCallbackScreen.routeName,
          ),
        ),
      );
      await tester.pumpAndSettle();
      return container;
    }

    testWidgets('recovery: sets recovery mode and routes home', (tester) async {
      final container = await pumpCallback(
        tester,
        params: const AuthCallbackParams(hadCode: true, hadError: false),
        hasSession: true,
      );
      expect(find.text('HOME'), findsOneWidget);
      expect(container.read(passwordRecoveryModeProvider), isTrue);
    });

    testWidgets('failed link: honest Urdu error, stays put', (tester) async {
      final container = await pumpCallback(
        tester,
        params: const AuthCallbackParams(hadCode: true, hadError: false),
        hasSession: false,
      );
      expect(find.text('یہ لنک کام نہیں کر رہا'), findsOneWidget);
      expect(find.text('لاگ ان صفحے پر جائیں'), findsOneWidget);
      expect(find.text('HOME'), findsNothing);
      expect(container.read(passwordRecoveryModeProvider), isFalse);

      await tester.ensureVisible(find.text('لاگ ان صفحے پر جائیں'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('لاگ ان صفحے پر جائیں'));
      await tester.pumpAndSettle();
      expect(find.text('HOME'), findsOneWidget);
    });

    testWidgets('plain visit: routes home, no recovery mode', (tester) async {
      final container = await pumpCallback(
        tester,
        params: AuthCallbackParams.none,
        hasSession: false,
      );
      expect(find.text('HOME'), findsOneWidget);
      expect(container.read(passwordRecoveryModeProvider), isFalse);
    });
  });
}
