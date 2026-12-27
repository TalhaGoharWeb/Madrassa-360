/// Wave G NEW-H1/NEW-H2 — per-platform update URLs + build compare.
///
/// The forced-update gate must never send a device another
/// platform's installer, and a same-version/higher-build release
/// must register as an update.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/update/update_service.dart';

const _apk =
    'https://example.com/releases/download/v1/app-arm64-v8a-release.apk';
const _exe = 'https://example.com/releases/download/v1/Madrassa360-Setup-1.exe';
const _page = 'https://example.com/releases';

void main() {
  group('compareSemver build number (NEW-H2)', () {
    test('higher build of same version is newer', () {
      expect(compareSemver('1.0.0+2', '1.0.0+1'), greaterThan(0));
      expect(compareSemver('1.0.0+1', '1.0.0+2'), lessThan(0));
    });
    test('build beats bare version; equal stays equal', () {
      expect(compareSemver('1.0.0+1', '1.0.0'), greaterThan(0));
      expect(compareSemver('1.0.0+1', '1.0.0+1'), 0);
      expect(compareSemver('1.0.1', '1.0.0+99'), greaterThan(0));
    });
    test('garbage never throws', () {
      expect(compareSemver('', '1.0.0'), lessThan(0));
      expect(compareSemver('1.0.0+abc', '1.0.0'), 0);
    });
  });

  group('selectPlatformDownloadUrl (NEW-H1)', () {
    test('each platform gets its own column', () {
      expect(
        selectPlatformDownloadUrl(
          platform: UpdatePlatform.android,
          androidUrl: _apk,
          windowsUrl: _exe,
          legacyUrl: _page,
        ),
        _apk,
      );
      expect(
        selectPlatformDownloadUrl(
          platform: UpdatePlatform.windows,
          androidUrl: _apk,
          windowsUrl: _exe,
          legacyUrl: _page,
        ),
        _exe,
      );
    });

    test('legacy neutral page is a valid fallback', () {
      expect(
        selectPlatformDownloadUrl(
          platform: UpdatePlatform.android,
          legacyUrl: _page,
        ),
        _page,
      );
    });

    test('wrong-platform legacy installer is never offered', () {
      // The brick case: row points at the .exe, Android is gated.
      expect(
        selectPlatformDownloadUrl(
          platform: UpdatePlatform.android,
          legacyUrl: _exe,
        ),
        isNull,
      );
      expect(
        selectPlatformDownloadUrl(
          platform: UpdatePlatform.windows,
          legacyUrl: _apk,
        ),
        isNull,
      );
    });

    test('swapped platform columns are rejected, fallback used', () {
      expect(
        selectPlatformDownloadUrl(
          platform: UpdatePlatform.android,
          androidUrl: _exe,
          legacyUrl: _page,
        ),
        _page,
      );
    });

    test('non-https and foreign installers are rejected', () {
      expect(
        selectPlatformDownloadUrl(
          platform: UpdatePlatform.android,
          androidUrl: 'http://example.com/app.apk',
        ),
        isNull,
      );
      expect(
        selectPlatformDownloadUrl(
          platform: UpdatePlatform.windows,
          windowsUrl: 'https://example.com/app.dmg',
        ),
        isNull,
      );
      expect(
        selectPlatformDownloadUrl(
          platform: UpdatePlatform.other,
          androidUrl: _apk,
          windowsUrl: _exe,
          legacyUrl: _page,
        ),
        _page,
      );
    });
  });

  testWidgets('no usable URL shows honest Urdu state, no dead button', (
    tester,
  ) async {
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: UpdateActionArea(
              result: UpdateCheckResult(
                decision: UpdateDecision.forcedUpdate,
                latestVersion: '2.0.0+5',
                minimumVersion: '2.0.0+5',
                downloadUrl: null,
              ),
            ),
          ),
        ),
      ),
    );
    expect(
      find.textContaining('ڈاؤن لوڈ لنک ابھی دستیاب نہیں'),
      findsOneWidget,
    );
    expect(find.byType(FilledButton), findsNothing);
  });
}
