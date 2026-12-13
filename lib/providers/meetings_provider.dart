/// اجلاس و فارغ التحصیل — پروائیڈرز
/// Meetings + alumni providers (Phase 15d). Bail out empty when
/// [currentTenantIdProvider] is null — never query unscoped.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/services/tenant_context.dart';
import '../data/models/meetings.dart';
import '../data/repositories/meetings_repository.dart';

final meetingsRepositoryProvider = Provider<IMeetingsRepository>(
  (ref) => MeetingsRepository(),
);

final meetingsProvider = FutureProvider<List<Meeting>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];
  return ref.watch(meetingsRepositoryProvider).listMeetings(tenantId: tenantId);
});

/// Alumni extras keyed by studentId.
final alumniProfilesProvider =
    FutureProvider<Map<String, AlumniProfile>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const {};
  return ref
      .watch(meetingsRepositoryProvider)
      .alumniProfiles(tenantId: tenantId);
});
