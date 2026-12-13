/// رپورٹ برانڈنگ (آف لائن)
/// Tenant branding for reports — OFFLINE-FIRST.
///
/// The reporting path must never touch the network, so branding is read
/// from the local `tenant_settings_cache` table (written by the sync
/// layer when connectivity exists), never from Supabase.
///
/// Cache payload contract (see docs/REPORTING.md):
/// ```json
/// {
///   "tenant":   { "name": "...", "name_urdu": "...", "logo_url": "...",
///                 "phone": "...", "email": "...", "address": "...",
///                 "city": "..." },
///   "settings": { "primary_color": "#0E7C5B", "secondary_color": "#14532D",
///                 "accent_color": "#F59E0B", "font": "NafeesNastaleeq" }
/// }
/// ```
/// The two maps are exactly what [TenantBranding.fromRows] expects, so any
/// writer that caches those rows keeps reports branded correctly.
///
/// Logo: a remote `logo_url` cannot be fetched offline. Reports use a
/// locally cached logo file when present:
/// `<app-support>/Madrassa360/branding/<tenantId>/logo.png`
/// (the writer that caches tenant settings should also cache the logo
/// bytes there, namespaced per tenant). Otherwise a neutral vector emblem is drawn in the
/// tenant's primary colour — never a broken image, never another
/// tenant's identity.

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../data/local/app_database.dart';
import '../../providers/tenant_branding_provider.dart';
import '../observability/app_logger.dart';
import '../security/safe_download.dart';

/// Branding snapshot used by every report header.
class ReportBranding {
  final String name;
  final String? nameUrdu;
  final String? addressLine;
  final String? phone;
  final String? email;

  /// Madrasa registration number for certificates; null when unset
  /// (builders leave a blank line — never invent one).
  final String? registrationNumber;

  /// Tenant-editable admission sharait (071); null = app default.
  final String? admissionRules;
  final Uint8List? logoBytes;
  final Color primary;
  final Color secondary;
  final Color accent;

  const ReportBranding({
    required this.name,
    this.nameUrdu,
    this.addressLine,
    this.phone,
    this.email,
    this.registrationNumber,
    this.admissionRules,
    this.logoBytes,
    required this.primary,
    required this.secondary,
    required this.accent,
  });

  factory ReportBranding.fromTenantBranding(
    TenantBranding b, {
    Uint8List? logoBytes,
  }) {
    return ReportBranding(
      name: b.name,
      nameUrdu: b.nameUrdu,
      addressLine: b.locationLine.isEmpty ? null : b.locationLine,
      phone: b.phone,
      email: b.email,
      registrationNumber: b.registrationNumber,
      admissionRules: b.admissionRules,
      logoBytes: logoBytes,
      primary: b.primaryColor,
      secondary: b.secondaryColor,
      accent: b.accentColor,
    );
  }

  /// Neutral product defaults — same values as [TenantBranding.fallback].
  factory ReportBranding.fallback() => const ReportBranding(
        name: 'مدرسہ 360',
        nameUrdu: 'مدرسہ 360',
        primary: Color(0xFF0E7C5B),
        secondary: Color(0xFF14532D),
        accent: Color(0xFFF59E0B),
      );

  bool get hasLogo => logoBytes != null && logoBytes!.isNotEmpty;

  /// Contact line for the header, e.g. "فون: 0300-1234567".
  String? get contactLine {
    final parts = <String>[
      if (phone != null && phone!.trim().isNotEmpty) 'فون: ${phone!.trim()}',
      if (email != null && email!.trim().isNotEmpty) email!.trim(),
    ];
    return parts.isEmpty ? null : parts.join('   |   ');
  }
}

/// Loads the tenant's branding for reports without any network access.
///
/// Falls back to [ReportBranding.fallback] when the cache is empty or
/// unreadable — the report still generates, just with neutral branding.
Future<ReportBranding> loadReportBranding(
  AppDatabase db,
  String tenantId,
) async {
  try {
    final rows = await db.customSelect(
      'SELECT payload FROM tenant_settings_cache '
      'WHERE tenant_id = ? LIMIT 1',
      variables: [Variable.withString(tenantId)],
    ).get();
    if (rows.isNotEmpty) {
      final payload = rows.first.data['payload'] as String?;
      if (payload != null && payload.isNotEmpty) {
        final decoded = jsonDecode(payload) as Map<String, dynamic>;
        // Tolerate writers that cache a flat map (tenant keys at top
        // level) instead of the {tenant, settings} envelope.
        final tenantRaw = decoded['tenant'];
        final tenant =
            tenantRaw is Map ? tenantRaw.cast<String, dynamic>() : decoded;
        final settings = (decoded['settings'] as Map?)?.cast<String, dynamic>();
        final branding = TenantBranding.fromRows(tenant, settings);
        // The per-madrassa "use logo on reports" toggle (migration 024):
        // off → draw the neutral emblem even when a logo is cached.
        final useLogo = (tenant['use_logo_on_reports'] as bool?) ?? true;
        final logo = useLogo ? await _loadCachedLogo(tenantId) : null;
        return ReportBranding.fromTenantBranding(branding, logoBytes: logo);
      }
    }
  } catch (e) {
    AppLogger().warning(
        'loadReportBranding: JSON decode failed, using fallback',
        error: e);
    // Corrupt cache / missing table: fall through to neutral branding.
  }
  return ReportBranding.fallback();
}

/// Reads the offline-cached logo file, if a previous sync cached it.
///
/// The path is tenant-scoped (`branding/<tenantId>/logo.png`) so one
/// tenant's logo can never leak into another tenant's reports.
/// Null when absent or unreadable — the header then draws a vector emblem.
/// Reads the offline-cached logo file, if a previous sync cached it.
///
/// The path is tenant-scoped (`branding/<tenantId>/logo.png`) so one
/// tenant's logo can never leak into another tenant's reports.
/// Null when absent or unreadable — the header then draws a vector emblem.
///
/// This is the single definition of the cache path — the writer
/// ([TenantLogoService]) and the sync layer must use this, never a
/// hard-coded duplicate.
Future<File> tenantLogoCacheFile(String tenantId) async {
  final support = await getApplicationSupportDirectory();
  return File(
      p.join(support.path, 'Madrassa360', 'branding', tenantId, 'logo.png'));
}

/// Writes the tenant's branding + logo into the offline cache.
///
/// Called whenever branding resolves from the network (see
/// [tenantBrandingCacheSyncProvider]) so that later offline report
/// generation still draws the madrassa's name and logo. Fire-and-forget
/// safe: every failure is swallowed — a stale or missing cache only means
/// neutral branding, never a crash.
///
/// The payload uses the `{tenant, settings}` envelope documented above;
/// the tenant map carries `use_logo_on_reports` so [loadReportBranding]
/// can honour the toggle offline.
Future<void> cacheReportBranding(
  AppDatabase db,
  String tenantId,
  TenantBranding branding,
) async {
  try {
    String? hexOf(Color c) =>
        '#${c.toARGB32().toRadixString(16).padLeft(8, '0').substring(2)}';
    final payload = jsonEncode({
      'tenant': {
        'name': branding.name,
        'name_urdu': branding.nameUrdu,
        'logo_url': branding.logoUrl,
        'use_logo_on_reports': branding.useLogoOnReports,
        'phone': branding.phone,
        'email': branding.email,
        'address': branding.address,
        'city': branding.city,
        'registration_number': branding.registrationNumber,
      },
      'settings': {
        'primary_color': hexOf(branding.primaryColor),
        'secondary_color': hexOf(branding.secondaryColor),
        'accent_color': hexOf(branding.accentColor),
        'font': branding.fontFamily,
        'admission_rules': branding.admissionRules,
      },
    });
    await db.customStatement(
      'INSERT INTO tenant_settings_cache (tenant_id, payload, cached_at) '
      'VALUES (?, ?, ?) '
      'ON CONFLICT (tenant_id) DO UPDATE SET '
      'payload = excluded.payload, cached_at = excluded.cached_at',
      [
        tenantId,
        payload,
        DateTime.now().millisecondsSinceEpoch ~/ 1000,
      ],
    );

    // Logo bytes: only when the tenant wants the logo on reports.
    final logoUrl = branding.logoUrl?.trim();
    final file = await tenantLogoCacheFile(tenantId);
    if (!branding.useLogoOnReports || logoUrl == null || logoUrl.isEmpty) {
      if (await file.exists()) await file.delete();
      return;
    }
    try {
      // Security: logoUrl is tenant-writable — fetch through SafeDownload
      // (https only, 5MB cap, no private/loopback hosts).
      final bytes = await SafeDownload.fetchBytes(logoUrl);
      if (bytes != null && bytes.isNotEmpty) {
        await file.parent.create(recursive: true);
        await file.writeAsBytes(bytes, flush: true);
      }
    } catch (e) {
      AppLogger().warning('cacheReportBranding failed', error: e);
      // Offline / bad URL: keep whatever was cached before.
    }
  } catch (e) {
    AppLogger().warning('cacheReportBranding failed', error: e);
    // Cache is best-effort — never break the UI over it.
  }
}

Future<Uint8List?> _loadCachedLogo(String tenantId) async {
  try {
    final file = await tenantLogoCacheFile(tenantId);
    if (await file.exists()) return await file.readAsBytes();
  } catch (e) {
    AppLogger().warning('_loadCachedLogo failed', error: e);
    // ignore — emblem fallback
  }
  return null;
}
