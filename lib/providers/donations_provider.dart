/// عطیات — پروائیڈرز (Phase 14b)
///
/// Bails out empty when [currentTenantIdProvider] is null — the
/// client never queries unscoped. RLS is the server enforcement.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/services/tenant_context.dart';
import '../data/models/donations.dart';
import '../data/repositories/donations_repository.dart';

final donationsRepositoryProvider = Provider<IDonationsRepository>(
  (ref) => DonationsRepository(),
);

/// Donors + donations for the عطیات home, loaded together.
final donationsDataProvider =
    FutureProvider<({List<Donor> donors, List<Donation> donations})>(
        (ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) {
    return (donors: const <Donor>[], donations: const <Donation>[]);
  }
  final repo = ref.watch(donationsRepositoryProvider);
  final results = await Future.wait([
    repo.listDonors(tenantId: tenantId),
    repo.listDonations(tenantId: tenantId),
  ]);
  return (
    donors: results[0] as List<Donor>,
    donations: results[1] as List<Donation>,
  );
});
