/// استاد PIN — پروائیڈرز
/// Teacher PIN providers (Phase 15c). The tenant switch lives on
/// tenant_settings.teacher_pin_enabled (077; member read /
/// tenant-admin write). Reads fall back to the device cache so the
/// gate keeps working offline on the shared phone; the cache is
/// refreshed on every successful read.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/services/supabase_service.dart';
import '../core/services/tenant_context.dart';
import '../core/teacher_pin/teacher_pin.dart';
import '../core/utils/network_timeout.dart';

final teacherPinStoreProvider = Provider<TeacherPinStore>(
  (ref) => TeacherPinStore(),
);

/// Is the teacher-PIN gate enabled for this tenant?
final teacherPinEnabledProvider = FutureProvider<bool>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return false;
  final store = ref.watch(teacherPinStoreProvider);
  try {
    final rows = await SupabaseService.client
        .from('tenant_settings')
        .select('teacher_pin_enabled')
        .eq('tenant_id', tenantId)
        .limit(1)
        .withNetworkTimeout();
    final list = rows as List;
    final enabled = list.isNotEmpty &&
        (list.first as Map<String, dynamic>)['teacher_pin_enabled'] == true;
    await store.setEnabledCached(tenantId, enabled);
    return enabled;
  } catch (_) {
    // Offline / pre-077 server: last known switch state on device.
    return store.enabledCached(tenantId);
  }
});
