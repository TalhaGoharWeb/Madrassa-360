/// اسناد ریپوزیٹری
/// Certificate types (Phase 8).
///
/// SCOPE: certificate GENERATION is real and already works through the
/// existing reporting engine ([ReportsService] +
/// `lib/core/reports/documents/student_documents.dart` — character and
/// transfer certificates). This file now holds ONLY the [CertificateType]
/// enum — the screen's type → report-id map.
///
/// ISSUANCE REGISTRY (REG-P2-026, closed Phase 15e): migration 079
/// added certificate_issuances + certificate_mint/verify RPCs.
/// [CertificateRepository] below is the real client: minting needs
/// connectivity + certificates.issue (server-enforced); verify is
/// cross-tenant minimal-fields for any logged-in user. Public
/// verification runs through the verify-certificate Edge Function.
library;

import 'dart:async';

import 'package:uuid/uuid.dart';

import '../../core/services/supabase_service.dart';
import '../../core/utils/network_timeout.dart';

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

class CertificateIssuance {
  final String serial;
  final String studentName;
  final String certType;
  final String issuedOn;
  const CertificateIssuance({
    required this.serial,
    required this.studentName,
    required this.certType,
    required this.issuedOn,
  });
}

class CertificateVerification {
  final String serial;
  final String status; // active | revoked
  final String certType;
  final String studentName;
  final String issuedOn;
  final String? madrasaName;
  const CertificateVerification({
    required this.serial,
    required this.status,
    required this.certType,
    required this.studentName,
    required this.issuedOn,
    this.madrasaName,
  });

  bool get isActive => status == 'active';
  String get typeLabelUr =>
      certType == 'transfer' ? 'منتقلی سرٹیفکیٹ' : 'کردار سرٹیفکیٹ';
}

abstract class CertificateRepository {
  /// SYNC-H6: [idempotencyKey] must be stable per logical mint
  /// attempt (the screen holds one per student+type+date until a
  /// mint succeeds). A timeout retry with the same key returns the
  /// ORIGINAL serial instead of minting a second registry row.
  Future<CertificateIssuance> mint({
    required String tenantId,
    required String studentId,
    required String certType,
    required DateTime issuedOn,
    String? idempotencyKey,
  });

  /// Null = no such serial (honest not-found).
  Future<CertificateVerification?> verify(String serial);
}

class SupabaseCertificateRepository implements CertificateRepository {
  @override
  Future<CertificateIssuance> mint({
    required String tenantId,
    required String studentId,
    required String certType,
    required DateTime issuedOn,
    String? idempotencyKey,
  }) async {
    final key = idempotencyKey ?? const Uuid().v4();
    Future<dynamic> call() => SupabaseService.client.rpc(
          'certificate_mint',
          params: {
            'p_tenant_id': tenantId,
            'p_student_id': studentId,
            'p_cert_type': certType,
            'p_issued_on': issuedOn.toIso8601String().substring(0, 10),
            'p_idempotency_key': key,
          },
        ).withNetworkTimeout();
    dynamic res;
    try {
      res = await call();
    } on TimeoutException {
      // Timeout ≠ failure: the mint may have committed. Retry once
      // with the SAME key — migration 086 dedupes on
      // (tenant_id, idempotency_key) and returns the original serial.
      res = await call();
    }
    final map = Map<String, dynamic>.from(res as Map);
    return CertificateIssuance(
      serial: '${map['serial']}',
      studentName: '${map['student_name']}',
      certType: '${map['cert_type']}',
      issuedOn: '${map['issued_on']}',
    );
  }

  @override
  Future<CertificateVerification?> verify(String serial) async {
    final res = await SupabaseService.client.rpc('certificate_verify',
        params: {'p_serial': serial.trim()}).withNetworkTimeout();
    if (res == null) return null;
    final map = Map<String, dynamic>.from(res as Map);
    return CertificateVerification(
      serial: '${map['serial']}',
      status: '${map['status']}',
      certType: '${map['cert_type']}',
      studentName: '${map['student_name']}',
      issuedOn: '${map['issued_on']}',
      madrasaName: map['madrasa_name'] as String?,
    );
  }
}
