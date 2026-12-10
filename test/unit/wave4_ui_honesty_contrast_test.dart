/// Wave 4 (W4A) — UI honesty + contrast regression tests.
///
/// Covers REG-P2-002 (orange CTA), REG-P2-003 (danger red), REG-P3-007
/// (secondary text), REG-P3-008 (gold icons), REG-P2-004 (tenant brand
/// contrast), REG-P1-002 (notification preferences persistence) and
/// REG-P2-006 (announcement load failure surfaced, not swallowed).
///
/// Contrast ratios are WCAG 2.x, computed by [AppColors.contrastRatio]
/// (the same code the theme uses) — the expected numbers below were
/// cross-checked with an independent Python implementation at fix time:
/// accentDark 5.02:1, error 5.62:1, textSecondary 5.83:1 on mint,
/// goldLight 4.49:1 on teal / 3.25:1 on the blended header tile.

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_colors.dart';
import 'package:madrasa_360/core/notifications/notification_models.dart';
import 'package:madrasa_360/core/notifications/notification_preferences.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/data/local/app_database.dart'
    hide NotificationPreferences;
import 'package:madrasa_360/providers/announcement_provider.dart';
import 'package:madrasa_360/providers/tenant_branding_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// White 15% over the teal header gradient — the effective background
/// behind the gold stat icons on the student profile header.
const _blendedHeaderTile = Color(0xFF33817A);

void main() {
  // ── Contrast helper sanity ──────────────────────────────────────
  group('AppColors.contrastRatio', () {
    test('white on black is 21:1, same colour is 1:1', () {
      expect(
        AppColors.contrastRatio(Colors.white, Colors.black),
        closeTo(21.0, 0.01),
      );
      expect(
        AppColors.contrastRatio(AppColors.primary, AppColors.primary),
        closeTo(1.0, 0.001),
      );
    });

    test('white on product teal is AA (6.36:1)', () {
      expect(
        AppColors.contrastRatio(Colors.white, AppColors.primary),
        closeTo(6.36, 0.05),
      );
    });
  });

  // ── REG-P2-002 / P2-003 / P3-007 — text colours ────────────────
  group('text contrast (REG-P2-002, REG-P2-003, REG-P3-007)', () {
    test('white on accentDark (CTA orange) is AA ≥ 4.5:1', () {
      expect(
        AppColors.contrastRatio(Colors.white, AppColors.accentDark),
        greaterThanOrEqualTo(4.5),
      );
    });

    test('white on error / absent / pastDue red is AA ≥ 4.5:1', () {
      for (final red in [
        AppColors.error,
        AppColors.absent,
        AppColors.pastDue,
      ]) {
        expect(
          AppColors.contrastRatio(Colors.white, red),
          greaterThanOrEqualTo(4.5),
          reason: 'white on $red',
        );
      }
    });

    test('textSecondary is AA on mint background and on white', () {
      expect(
        AppColors.contrastRatio(AppColors.textSecondary, AppColors.background),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        AppColors.contrastRatio(AppColors.textSecondary, Colors.white),
        greaterThanOrEqualTo(4.5),
      );
    });
  });

  // ── REG-P3-008 — gold icons ─────────────────────────────────────
  group('gold icon contrast (REG-P3-008)', () {
    test('old gold fails 3:1 on white — that is why goldLight exists', () {
      expect(
        AppColors.contrastRatio(AppColors.gold, Colors.white),
        lessThan(3.0),
      );
      expect(
        AppColors.contrastRatio(AppColors.gold, AppColors.primary),
        lessThan(3.0),
      );
    });

    test('goldLight is ≥ 3:1 on teal and on the blended header tile', () {
      expect(
        AppColors.contrastRatio(AppColors.goldLight, AppColors.primary),
        greaterThanOrEqualTo(3.0),
      );
      expect(
        AppColors.contrastRatio(AppColors.goldLight, _blendedHeaderTile),
        greaterThanOrEqualTo(3.0),
      );
    });
  });

  // ── REG-P2-004 — tenant brand contrast ──────────────────────────
  group('onColorFor (REG-P2-004)', () {
    test('dark brand colour → white foreground', () {
      expect(
        AppColors.onColorFor(AppColors.primary),
        Colors.white,
      );
      expect(
        AppColors.onColorFor(const Color(0xFF14532D)),
        Colors.white,
      );
    });

    test('light brand colour → black foreground', () {
      expect(
        AppColors.onColorFor(Colors.white),
        Colors.black,
      );
      // Amber accent from the branding test fixture.
      expect(
        AppColors.onColorFor(const Color(0xFFF59E0B)),
        Colors.black,
      );
    });
  });

  group('withTenantBranding (REG-P2-004)', () {
    TenantBranding brandingWith(Color primary, Color accent) => TenantBranding(
          name: 'ٹیسٹ مدرسہ',
          primaryColor: primary,
          secondaryColor: primary,
          accentColor: accent,
          fontFamily: 'JameelNooriNastaleeq',
          language: 'ur',
        );

    test('light brand colours get black foregrounds everywhere', () {
      final theme = AppTheme.lightTheme.withTenantBranding(
        brandingWith(const Color(0xFFF59E0B), const Color(0xFFF5D76E)),
      );
      expect(theme.colorScheme.onPrimary, Colors.black);
      expect(theme.colorScheme.onSecondary, Colors.black);
      expect(theme.colorScheme.onTertiary, Colors.black);
      expect(theme.appBarTheme.foregroundColor, Colors.black);
      expect(theme.appBarTheme.titleTextStyle?.color, Colors.black);
      expect(theme.appBarTheme.iconTheme?.color, Colors.black);
      expect(theme.floatingActionButtonTheme.foregroundColor, Colors.black);
    });

    test('dark brand colours keep white foregrounds', () {
      final theme = AppTheme.lightTheme.withTenantBranding(
        brandingWith(AppColors.primary, AppColors.primaryDark),
      );
      expect(theme.colorScheme.onPrimary, Colors.white);
      expect(theme.appBarTheme.foregroundColor, Colors.white);
      expect(theme.appBarTheme.titleTextStyle?.color, Colors.white);
    });

    test('brand colours themselves are applied, not just foregrounds', () {
      const brand = Color(0xFF0E7C5B);
      final theme = AppTheme.lightTheme.withTenantBranding(
        brandingWith(brand, brand),
      );
      expect(theme.colorScheme.primary, brand);
      expect(theme.appBarTheme.backgroundColor, brand);
    });
  });

  // ── REG-P1-002 — notification preferences persistence ───────────
  group('NotificationPreferences (REG-P1-002)', () {
    late AppDatabase db;
    late NotificationPreferences prefs;
    const userId = 'user-1';
    const tenantId = 'tenant-1';

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      prefs = NotificationPreferences(db);
    });

    tearDown(() async {
      await db.close();
    });

    test('missing row means enabled (default-on contract)', () async {
      for (final channel in NotificationChannelId.implemented) {
        expect(
          await prefs.isEnabled(
              userId: userId, tenantId: tenantId, channel: channel),
          isTrue,
          reason: channel,
        );
      }
    });

    test('toggle off persists and survives a fresh read (reload)', () async {
      await prefs.setEnabled(
        userId: userId,
        tenantId: tenantId,
        channel: NotificationChannelId.push,
        enabled: false,
      );
      // Fresh service instance, same database — what a screen reload sees.
      final reloaded = NotificationPreferences(db);
      expect(
        await reloaded.isEnabled(
          userId: userId,
          tenantId: tenantId,
          channel: NotificationChannelId.push,
        ),
        isFalse,
      );
      // Other channels untouched — still default-on.
      expect(
        await reloaded.isEnabled(
          userId: userId,
          tenantId: tenantId,
          channel: NotificationChannelId.email,
        ),
        isTrue,
      );
    });

    test('toggle off then on restores enabled', () async {
      await prefs.setEnabled(
        userId: userId,
        tenantId: tenantId,
        channel: NotificationChannelId.email,
        enabled: false,
      );
      await prefs.setEnabled(
        userId: userId,
        tenantId: tenantId,
        channel: NotificationChannelId.email,
        enabled: true,
      );
      expect(
        await prefs.isEnabled(
          userId: userId,
          tenantId: tenantId,
          channel: NotificationChannelId.email,
        ),
        isTrue,
      );
    });

    test('watchAll emits the toggled value', () async {
      final first =
          await prefs.watchAll(userId: userId, tenantId: tenantId).first;
      expect(first[NotificationChannelId.push], isTrue);
      await prefs.setEnabled(
        userId: userId,
        tenantId: tenantId,
        channel: NotificationChannelId.push,
        enabled: false,
      );
      final after =
          await prefs.watchAll(userId: userId, tenantId: tenantId).first;
      expect(after[NotificationChannelId.push], isFalse);
      expect(after[NotificationChannelId.inApp], isTrue);
    });
  });

  // ── REG-P2-006 — announcement load failure ──────────────────────
  group('AnnouncementNotifier.load failure (REG-P2-006)', () {
    final refProvider = Provider<Ref>((ref) => ref);

    test('Postgrest failure surfaces an error state, not an empty list',
        () async {
      final container = ProviderContainer(overrides: [
        currentTenantIdProvider.overrideWithValue('tenant-1'),
      ]);
      addTearDown(container.dispose);
      final ref = container.read(refProvider);
      final notifier = AnnouncementNotifier(
        ref,
        client: _ThrowingSupabaseClient(
          const PostgrestException(message: 'simulated load failure'),
        ),
      );

      await notifier.load();

      expect(notifier.state.isLoading, isFalse);
      expect(notifier.state.announcements, isEmpty);
      expect(notifier.state.error, isNotNull);
      expect(notifier.state.error, contains('اعلانات لوڈ نہیں ہو سکے'));
    });

    test('generic failure also surfaces an error state', () async {
      final container = ProviderContainer(overrides: [
        currentTenantIdProvider.overrideWithValue('tenant-1'),
      ]);
      addTearDown(container.dispose);
      final ref = container.read(refProvider);
      final notifier = AnnouncementNotifier(
        ref,
        client: _ThrowingSupabaseClient(Exception('network down')),
      );

      await notifier.load();

      expect(notifier.state.isLoading, isFalse);
      expect(notifier.state.error, isNotNull);
    });

    test('no tenant → early return, no error, no crash', () async {
      final container = ProviderContainer(overrides: [
        currentTenantIdProvider.overrideWithValue(null),
      ]);
      addTearDown(container.dispose);
      final ref = container.read(refProvider);
      final notifier = AnnouncementNotifier(
        ref,
        client: _ThrowingSupabaseClient(Exception('must not be called')),
      );

      await notifier.load();

      expect(notifier.state.isLoading, isFalse);
      expect(notifier.state.error, isNull);
      expect(notifier.state.announcements, isEmpty);
    });
  });
}

/// Test double: every table operation throws, simulating a failed
/// Supabase read (network drop, RLS denial, server error).
class _ThrowingSupabaseClient extends SupabaseClient {
  _ThrowingSupabaseClient(this._error)
      : super('http://localhost:54321', 'test-key');

  final Object _error;

  @override
  SupabaseQueryBuilder from(String table) {
    throw _error;
  }
}
