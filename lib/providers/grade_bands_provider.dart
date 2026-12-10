/// گریڈ بینڈ پروائیڈر — REG-P2-023
///
/// Reads the active tenant's grade bands from `tenant_settings`
/// (migration 058, `grade_bands` JSONB) and exposes them as a
/// [GradeBands] value. Screens that render a grade watch this provider
/// and pass the bands to `SubjectResult.gradeWith` / `StudentResult
/// .gradeWith` / `gradeFor(percentage, bands)`; anything that does not
/// gets [GradeBands.defaults] — the same Urdu scale the app showed
/// before migration 058.
///
/// Failure policy: logged-out, unreadable row, NULL column, or a
/// malformed stored value all yield [GradeBands.defaults]. Grading
/// must never crash the UI or invent a different scale — the default
/// is the documented fallback, and the server CHECK on `grade_bands`
/// prevents malformed values from being stored in the first place.
/// (The read itself uses the existing `tenant_settings` member-read
/// policy, 004; no new RLS is needed.)

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/observability/app_logger.dart';
import '../core/services/supabase_service.dart';
import '../core/services/tenant_context.dart';
import '../core/utils/network_timeout.dart';
import '../data/models/grade_bands.dart';

/// Grade bands for the active tenant; [GradeBands.defaults] when there
/// is no tenant or the stored value is missing/malformed/unreadable.
final gradeBandsProvider = FutureProvider<GradeBands>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return GradeBands.defaults;
  try {
    final row = await SupabaseService.client
        .from('tenant_settings')
        .select('grade_bands')
        .eq('tenant_id', tenantId)
        .maybeSingle()
        .withNetworkTimeout();
    if (row == null) return GradeBands.defaults;
    return GradeBands.tryParse(row['grade_bands']) ?? GradeBands.defaults;
  } catch (e) {
    AppLogger().warning('gradeBandsProvider failed', error: e);
    // Offline / RLS hiccup: grade with the default scale rather than
    // failing the screen. The stored value is CHECK-validated
    // server-side, so a malformed row cannot be a live state.
    return GradeBands.defaults;
  }
});
