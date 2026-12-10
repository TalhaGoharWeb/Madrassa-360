/// اسناد ریپوزیٹری
/// Certificate types (Phase 8).
///
/// SCOPE: certificate GENERATION is real and already works through the
/// existing reporting engine ([ReportsService] +
/// `lib/core/reports/documents/student_documents.dart` — character and
/// transfer certificates). This file now holds ONLY the [CertificateType]
/// enum — the screen's type → report-id map.
///
/// ISSUANCE HISTORY REMOVED (REG-P2-026, Wave 4 mop-up): the
/// [CertificateRepository] interface, [CertificateIssuance] model and
/// [UnavailableCertificateRepository] (every call threw
/// [BackendUnavailableException] — no issuance table exists, see
/// `docs/audit-backend-capabilities.md`) were deleted together with the
/// history tab and the certificate provider. No issuance record is kept
/// anywhere. When a backend issuance table lands, history can be re-added
/// against it; until then this enum is the only certificate-tracking
/// code in the app.

/// سند کی قسم — maps 1:1 to real report ids in [ReportCatalog].
enum CertificateType {
  /// کردار سرٹیفکیٹ → report id `character_certificate`
  character('character_certificate', 'کردار سرٹیفکیٹ'),

  /// منتقلی سرٹیفکیٹ → report id `transfer_certificate`
  transfer('transfer_certificate', 'منتقلی سرٹیفکیٹ');

  /// The real report id in [ReportCatalog] / [ReportsService].
  final String reportId;

  /// Urdu label shown in the UI.
  final String labelUr;

  const CertificateType(this.reportId, this.labelUr);
}
