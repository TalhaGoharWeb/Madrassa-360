/// مسجد — پروائیڈرز
/// Masjid providers (Phase 15d). Bail out empty when
/// [currentTenantIdProvider] is null — never query unscoped.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/services/tenant_context.dart';
import '../data/models/masjid.dart';
import '../data/repositories/masjid_repository.dart';
import '../presentation/screens/daily_records/daily_record_widgets.dart'
    show recordToday;

final masjidRepositoryProvider = Provider<IMasjidRepository>(
  (ref) => MasjidRepository(),
);

/// All six prayers in display order; unset ones carry null times.
final prayerTimesProvider = FutureProvider<List<PrayerTime>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];
  final set =
      await ref.watch(masjidRepositoryProvider).prayerTimes(tenantId: tenantId);
  final byPrayer = {for (final t in set) t.prayer: t};
  return [
    for (final p in Prayer.values)
      byPrayer[p] ?? PrayerTime(tenantId: tenantId, prayer: p),
  ];
});

/// Duty roster for the current week (today .. today+6).
final masjidDutiesProvider = FutureProvider<List<MasjidDuty>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];
  final today = recordToday();
  return ref.watch(masjidRepositoryProvider).duties(
        tenantId: tenantId,
        from: today,
        to: today.add(const Duration(days: 6)),
      );
});

final khutbahProvider = FutureProvider<List<KhutbahEntry>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];
  return ref.watch(masjidRepositoryProvider).khutbah(tenantId: tenantId);
});
