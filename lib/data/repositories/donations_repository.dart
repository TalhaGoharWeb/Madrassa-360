/// عطیات — ریپوزیٹری (Phase 14b, migration 070)
///
/// WRITE PATH — the atomic `donation_record` RPC (fee_apply_payment
/// pattern, 048/053): donor resolve/create + income
/// draft→approved→posted in one server transaction, idempotent on
/// the client-generated key, receipt number minted server-side.
/// Recording requires connectivity — stated honestly in the UI;
/// there is no offline queue for donations in this phase.
///
/// READS — direct Supabase selects on `donors` and the donation-fund
/// rows of `income`. RLS is the enforcement (donations.view sees
/// donation funds only; finance.view sees all income — migration
/// 070); the tenant_id filters here are scoping, not authority.
library;

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/services/supabase_service.dart';
import '../../core/utils/network_timeout.dart';
import '../../core/utils/paged_query.dart';
import '../models/donations.dart';
import '../models/finance.dart';

abstract class IDonationsRepository {
  /// All donors of the tenant, name-ordered.
  Future<List<Donor>> listDonors({required String tenantId});

  /// Donation-fund income rows, newest first. Draft/void rows are
  /// included so the register can show their honest status; totals
  /// count posted only (see FundTotals).
  /// [limit] null (default) = complete register, paged past the
  /// 1,000-row cap — fund totals fold this list, so a silent window
  /// would under-report money (PERF-H3).
  Future<List<Donation>> listDonations({
    required String tenantId,
    int? limit,
  });

  /// Record one donation atomically via the RPC. [idempotencyKey]
  /// must be stable per logical attempt: a retry with the same key
  /// returns the original row instead of double-recording.
  Future<RecordedDonation> recordDonation({
    required String tenantId,
    required DonationFund fund,
    required int amountPaisa,
    PaymentMethod method = PaymentMethod.cash,
    DateTime? receivedOn,
    String? donorId,
    String? donorName,
    String? donorPhone,
    String? donorAddress,
    bool anonymous = false,
    String? notes,
    required String idempotencyKey,
  });

  /// Update donor contact details (donations.record, RLS-enforced).
  Future<void> updateDonor(Donor donor);
}

class DonationsRepository implements IDonationsRepository {
  /// [client] is a test seam (daily-records pattern).
  DonationsRepository({SupabaseClient? client}) : _clientOverride = client;

  final SupabaseClient? _clientOverride;

  SupabaseClient get _client => _clientOverride ?? SupabaseService.client;

  static const _fundValues = [
    'donation',
    'zakat',
    'sadqa',
    'fitrana',
    'construction',
    'other',
  ];

  @override
  Future<List<Donor>> listDonors({required String tenantId}) async {
    return fetchAllPages(
      (from, to) => _client
          .from('donors')
          .select('id, tenant_id, name, phone, address, notes')
          .eq('tenant_id', tenantId)
          .order('name')
          .order('id')
          .range(from, to),
      Donor.fromJson,
    );
  }

  @override
  Future<List<Donation>> listDonations({
    required String tenantId,
    int? limit,
  }) async {
    return fetchAllPages(
      (from, to) => _client
          .from('income')
          .select('id, tenant_id, source_type, donor_id, donor_name, amount, '
              'method, received_date, receipt_number, description, status')
          .eq('tenant_id', tenantId)
          .inFilter('source_type', _fundValues)
          .isFilter('deleted_at', null)
          .order('received_date', ascending: false)
          .order('created_at', ascending: false)
          .order('id')
          .range(from, to),
      Donation.fromJson,
      maxRows: limit,
    );
  }

  @override
  Future<RecordedDonation> recordDonation({
    required String tenantId,
    required DonationFund fund,
    required int amountPaisa,
    PaymentMethod method = PaymentMethod.cash,
    DateTime? receivedOn,
    String? donorId,
    String? donorName,
    String? donorPhone,
    String? donorAddress,
    bool anonymous = false,
    String? notes,
    required String idempotencyKey,
  }) async {
    final res = await _client.rpc('donation_record', params: {
      'p_tenant_id': tenantId,
      'p_fund_type': fund.dbValue,
      'p_amount_paisa': amountPaisa,
      'p_method': method.dbValue,
      'p_received_on':
          (receivedOn ?? DateTime.now()).toIso8601String().substring(0, 10),
      'p_donor_id': donorId,
      'p_donor_name': donorName,
      'p_donor_phone': donorPhone,
      'p_donor_address': donorAddress,
      'p_anonymous': anonymous,
      'p_notes': notes,
      'p_idempotency_key': idempotencyKey,
    }).withNetworkTimeout();
    return RecordedDonation.fromJson(Map<String, dynamic>.from(res as Map));
  }

  @override
  Future<void> updateDonor(Donor donor) async {
    await _client
        .from('donors')
        .update({
          'name': donor.name,
          'phone': donor.phone,
          'address': donor.address,
          'notes': donor.notes,
        })
        .eq('id', donor.id)
        .eq('tenant_id', donor.tenantId)
        .withNetworkTimeout();
  }
}
