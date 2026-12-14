/// Tenant branding + module gating — Phase 4 (SaaS transformation).
///
/// [TenantBranding] is the single source of institution identity for the UI.
/// It loads the active tenant's `tenants` row (name, logo, contact) and its
/// `tenant_settings` row (colours, font, language) and exposes them as a
/// plain immutable model. Screens drive app-bar titles, logos, contact info
/// and theme accents from this provider — never from hard-coded constants.
///
/// [tenantModulesProvider] exposes the set of module keys the active tenant
/// has enabled (`tenant_modules`). Navigation (bottom nav, drawer, dashboard
/// cards) must hide/disable anything not in this set.
///
/// Logged-out / null-tenant handling: branding falls back to neutral product
/// defaults ([TenantBranding.fallback]); modules return an empty set and
/// [isModuleEnabledProvider] FAILS CLOSED on "not loaded yet" (REG-P2-009):
/// a null module set hides the module until it loads, so an unlicensed
/// module is never shown while the tenant resolves. Permissions are still
/// enforced independently.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/constants/app_colors.dart';
import '../core/observability/app_logger.dart';
import '../core/services/supabase_service.dart';
import '../core/services/tenant_context.dart';
import '../core/utils/network_timeout.dart';
import '../core/utils/paged_query.dart';

// ─────────────────────────────────────────────
// Model
// ─────────────────────────────────────────────

/// Institution identity + visual settings for the active tenant.
class TenantBranding {
  final String name;
  final String? nameUrdu;
  final String? logoUrl;
  final String? phone;
  final String? email;
  final String? website;
  final String? address;
  final String? city;

  /// Madrasa registration number (`tenants.registration_number`,
  /// edited in master admin) — printed on certificates when set.
  final String? registrationNumber;
  final Color primaryColor;
  final Color secondaryColor;
  final Color accentColor;
  final String fontFamily;

  /// NOTE (REG-P2-001): there is no `darkModeEnabled` field any more. The
  /// tenant `dark_mode_enabled` setting promised a dark mode that did not
  /// exist (`AppTheme.darkTheme` just returned the light theme), so the
  /// setting was removed instead of left in place. The database column
  /// is untouched — only the client stops reading it.
  final String language;

  /// Per-madrassa toggle (migration 024): draw the uploaded logo on
  /// generated reports, certificates, papers and other documents.
  /// Defaults to true — an uploaded logo appears on documents at once.
  final bool useLogoOnReports;

  /// Tenant-editable admission sharait (migration 071,
  /// `tenant_settings.admission_rules`); null = app default rules.
  final String? admissionRules;

  const TenantBranding({
    required this.name,
    this.nameUrdu,
    this.logoUrl,
    this.phone,
    this.email,
    this.website,
    this.address,
    this.city,
    this.registrationNumber,
    required this.primaryColor,
    required this.secondaryColor,
    required this.accentColor,
    required this.fontFamily,
    required this.language,
    this.useLogoOnReports = true,
    this.admissionRules,
  });

  /// Neutral product defaults used when logged out or when the tenant row
  /// cannot be loaded. Contains no institution identity.
  factory TenantBranding.fallback() => const TenantBranding(
        name: 'مدرسہ 360',
        nameUrdu: 'مدرسہ 360',
        primaryColor: AppColors.primary,
        secondaryColor: AppColors.primaryDark,
        accentColor: AppColors.warning,
        fontFamily: 'NafeesNastaleeq',
        language: 'ur',
      );

  /// Maps a stored font name to a bundled family (REG-P3-019; phase 4).
  ///
  /// Tenant `tenant_settings.font` rows written before the font swap
  /// store 'JameelNooriNastaleeq' / 'JameelNooriKasheeda'; both Jameel
  /// TTFs were removed from the bundle, so those values would fall back
  /// to a platform system font. Normalize them to the bundled Nafees
  /// family. 'NotoNaskhArabic' rows (written while the old policy split
  /// body text to Naskh) also normalize to Nafees: the binding rule
  /// (user, 2026-12-11) is Nastaleeq for ALL text, and Naskh is no
  /// longer declared in pubspec.yaml. Only 'NafeesNastaleeq' can
  /// resolve — anything else renders Urdu in the platform system font,
  /// which reads as "the Urdu font didn't load".
  static String normalizeFontFamily(String? raw) {
    final v = raw?.trim();
    if (v == null || v.isEmpty) return 'NafeesNastaleeq';
    switch (v) {
      case 'JameelNooriNastaleeq':
      case 'JameelNooriKasheeda':
      case 'NotoNaskhArabic':
        return 'NafeesNastaleeq';
      case 'NafeesNastaleeq':
        return v;
      default:
        return 'NafeesNastaleeq';
    }
  }

  /// Builds branding from a `tenants` row joined with its `tenant_settings`
  /// row (settings may be null — column defaults then apply).
  factory TenantBranding.fromRows(
    Map<String, dynamic> tenant,
    Map<String, dynamic>? settings,
  ) {
    final s = settings ?? const <String, dynamic>{};
    return TenantBranding(
      name: (tenant['name'] as String?)?.trim().isNotEmpty == true
          ? (tenant['name'] as String).trim()
          : 'مدرسہ 360',
      nameUrdu: tenant['name_urdu'] as String?,
      logoUrl: tenant['logo_url'] as String?,
      phone: tenant['phone'] as String?,
      email: tenant['email'] as String?,
      website: tenant['website'] as String?,
      address: tenant['address'] as String?,
      city: tenant['city'] as String?,
      registrationNumber: tenant['registration_number'] as String?,
      primaryColor:
          _parseColor(s['primary_color'] as String?, AppColors.primary),
      secondaryColor:
          _parseColor(s['secondary_color'] as String?, AppColors.primaryDark),
      accentColor: _parseColor(s['accent_color'] as String?, AppColors.warning),
      fontFamily: normalizeFontFamily(s['font'] as String?),
      language: (s['language'] as String?) ?? 'ur',
      useLogoOnReports: (tenant['use_logo_on_reports'] as bool?) ?? true,
      admissionRules: s['admission_rules'] as String?,
    );
  }

  /// Display name honouring the UI language: Urdu name when available.
  String displayName({bool urdu = true}) {
    if (urdu && nameUrdu != null && nameUrdu!.trim().isNotEmpty) {
      return nameUrdu!.trim();
    }
    return name;
  }

  /// One-line location string, e.g. "قصور، پنجاب". Empty when unknown.
  String get locationLine {
    final parts = [
      if (address != null && address!.trim().isNotEmpty) address!.trim(),
      if (city != null && city!.trim().isNotEmpty) city!.trim(),
    ];
    return parts.join('، ');
  }

  bool get hasLogo => logoUrl != null && logoUrl!.trim().isNotEmpty;
  bool get hasContact =>
      (phone != null && phone!.trim().isNotEmpty) ||
      (email != null && email!.trim().isNotEmpty);

  /// Parses '#RRGGBB' / 'RRGGBB' / '#AARRGGBB'; falls back on any bad input.
  static Color _parseColor(String? hex, Color fallback) {
    if (hex == null) return fallback;
    var h = hex.trim().replaceFirst('#', '');
    if (h.length == 6) h = 'FF$h';
    if (h.length != 8) return fallback;
    final v = int.tryParse(h, radix: 16);
    return v == null ? fallback : Color(v);
  }
}

// ─────────────────────────────────────────────
// Branding provider
// ─────────────────────────────────────────────

/// Branding for the active tenant. Falls back to neutral product defaults
/// when logged out or when the rows cannot be read.
final tenantBrandingProvider = FutureProvider<TenantBranding>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return TenantBranding.fallback();

  final client = SupabaseService.client;
  final results = await Future.wait([
    client
        .from('tenants')
        .select('name, name_urdu, logo_url, use_logo_on_reports, phone, '
            'email, website, address, city, registration_number')
        .eq('id', tenantId)
        .maybeSingle(),
    client
        .from('tenant_settings')
        .select('language, primary_color, secondary_color, accent_color, font')
        .eq('tenant_id', tenantId)
        .maybeSingle(),
  ]).withNetworkTimeout();

  final tenantRow = results[0];
  if (tenantRow == null) return TenantBranding.fallback();
  final settingsRow = results[1];
  // Phase 14d: admission_rules arrives with migration 071. Read it
  // in a separate best-effort query so branding (and every screen
  // behind it) keeps working on a server that has not applied 071
  // yet — the sharait page then prints the app default.
  String? admissionRules;
  try {
    final rulesRow = await client
        .from('tenant_settings')
        .select('admission_rules')
        .eq('tenant_id', tenantId)
        .maybeSingle()
        .withNetworkTimeout();
    admissionRules = rulesRow?['admission_rules'] as String?;
  } catch (e) {
    AppLogger().debug('admission_rules unavailable (pre-071?): $e');
    admissionRules = null;
  }
  return TenantBranding.fromRows(tenantRow, {
    ...?settingsRow,
    'admission_rules': admissionRules,
  });
});

// ─────────────────────────────────────────────
// Module gating
// ─────────────────────────────────────────────

/// Keys of the modules the active tenant has enabled (from
/// `tenant_modules`). Empty when logged out. On read failure it also
/// returns empty, so module-gated navigation fails closed (hides the
/// module) rather than leaking unlicensed UI — and a still-loading set
/// (`valueOrNull == null`) fails closed the same way in
/// [isModuleEnabledProvider] / [buildNavTabs] (REG-P2-009).
/// Last successfully read module set per tenant (sweep F5): a
/// transient read failure must not make every module tile vanish
/// as if the modules were disabled. Fail-closed only when nothing
/// was ever read for this tenant.
final _lastKnownModules = <String, Set<String>>{};

final tenantModulesProvider = FutureProvider<Set<String>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return <String>{};
  try {
    // withNetworkTimeout: a stalled query must not pend forever — while
    // this provider loads, the dashboard shows skeletons and hides
    // module-gated tiles, so an indefinite pend reads as a greyed-out
    // dashboard section (owner report 13 Dec 2026). On timeout the
    // catch below fails closed with an empty set, like any read error.
    final rows = await fetchAllPages(
      (from, to) => SupabaseService.client
          .from('tenant_modules')
          .select('module')
          .eq('tenant_id', tenantId)
          .eq('enabled', true)
          .order('module')
          .range(from, to),
      (r) => r,
    );
    final modules = <String>{
      for (final r in (rows as List))
        (r as Map<String, dynamic>)['module'] as String
    };
    _lastKnownModules[tenantId] = modules;
    return modules;
  } catch (e) {
    AppLogger().warning('tenantModulesProvider failed', error: e);
    // Offline / RLS hiccup: last-known set if we have one (tiles do
    // not vanish on a blip); otherwise fail closed for gating
    // decisions made through buildNavTabs (REG-P2-009).
    return _lastKnownModules[tenantId] ?? <String>{};
  }
});

/// Applies a tenant's brand colours to a [ThemeData].
///
/// Used by the app root so the whole app (app bars, buttons, FABs,
/// colour scheme) follows the active tenant's branding. Typography is
/// intentionally untouched — Nafees Nastaleeq stays the UI display font.
///
/// Contrast (REG-P2-004): a tenant colour is arbitrary, so every
/// foreground paired with it is chosen by luminance
/// ([AppColors.onColorFor]) instead of assuming white text works.
/// The app-bar title style and icon theme are overridden too — the base
/// theme hardcodes them white, which would be unreadable on a light
/// brand colour.
extension TenantBrandedTheme on ThemeData {
  ThemeData withTenantBranding(TenantBranding branding) {
    final onPrimary = AppColors.onColorFor(branding.primaryColor);
    final onSecondary = AppColors.onColorFor(branding.secondaryColor);
    final onAccent = AppColors.onColorFor(branding.accentColor);
    return copyWith(
      colorScheme: colorScheme.copyWith(
        primary: branding.primaryColor,
        onPrimary: onPrimary,
        secondary: branding.secondaryColor,
        onSecondary: onSecondary,
        tertiary: branding.accentColor,
        onTertiary: onAccent,
      ),
      appBarTheme: appBarTheme.copyWith(
        backgroundColor: branding.primaryColor,
        foregroundColor: onPrimary,
        titleTextStyle: appBarTheme.titleTextStyle?.copyWith(
          color: onPrimary,
        ),
        iconTheme: IconThemeData(color: onPrimary),
      ),
      floatingActionButtonTheme: floatingActionButtonTheme.copyWith(
        backgroundColor: branding.accentColor,
        foregroundColor: onAccent,
      ),
      // Merge, never replace wholesale (UI medium audit): the old
      // styleFrom dropped the base padding, 12dp shape, elevation and
      // Nastaleeq button text style for every branded tenant.
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: (elevatedButtonTheme.style ?? const ButtonStyle()).copyWith(
          backgroundColor: WidgetStatePropertyAll(branding.primaryColor),
          foregroundColor: WidgetStatePropertyAll(onPrimary),
        ),
      ),
    );
  }
}

/// Whether [module] is enabled for the active tenant.
///
/// FAILS CLOSED (REG-P2-009): while the module set is still loading
/// (`valueOrNull == null`) this returns `false` — the module stays
/// hidden until the tenant's set loads, mirroring the dashboards and
/// [buildNavTabs] (`enabledModules != null && contains`). A loaded
/// empty set (logged out / no modules) also returns `false`.
final isModuleEnabledProvider = Provider.family<bool, String>((ref, module) {
  final modules = ref.watch(tenantModulesProvider).valueOrNull;
  if (modules == null) return false; // still loading — fail closed
  return modules.contains(module);
});
