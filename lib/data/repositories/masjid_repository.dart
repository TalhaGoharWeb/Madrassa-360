/// مسجد ریپوزیٹری
/// Masjid repository (Phase 15d, migration 078). Direct Supabase
/// writes, RLS-enforced; editing requires connectivity (stated in
/// UI). Prayer times upsert on UNIQUE(tenant_id, prayer).
library;

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/services/supabase_service.dart';
import '../../core/utils/network_timeout.dart';
import '../models/masjid.dart';

abstract class IMasjidRepository {
  /// Set prayer times only; unset prayers are absent (UI fills).
  Future<List<PrayerTime>> prayerTimes({required String tenantId});
  Future<void> savePrayerTime(PrayerTime time);

  Future<List<MasjidDuty>> duties({
    required String tenantId,
    required DateTime from,
    required DateTime to,
  });
  Future<MasjidDuty> saveDuty(MasjidDuty duty);
  Future<void> deleteDuty({required String tenantId, required String dutyId});

  Future<List<KhutbahEntry>> khutbah({required String tenantId});
  Future<KhutbahEntry> saveKhutbah(KhutbahEntry entry);
  Future<void> deleteKhutbah(
      {required String tenantId, required String entryId});
}

class MasjidRepository implements IMasjidRepository {
  MasjidRepository({SupabaseClient? client}) : _clientOverride = client;

  final SupabaseClient? _clientOverride;
  SupabaseClient get _client => _clientOverride ?? SupabaseService.client;

  @override
  Future<List<PrayerTime>> prayerTimes({required String tenantId}) async {
    final rows = await _client
        .from('masjid_prayer_times')
        .select()
        .eq('tenant_id', tenantId)
        .withNetworkTimeout();
    return (rows as List)
        .map((r) => PrayerTime.fromJson(r as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<void> savePrayerTime(PrayerTime time) async {
    await _client
        .from('masjid_prayer_times')
        .upsert(
          time.toUpsertJson(),
          onConflict: 'tenant_id,prayer',
        )
        .withNetworkTimeout();
  }

  @override
  Future<List<MasjidDuty>> duties({
    required String tenantId,
    required DateTime from,
    required DateTime to,
  }) async {
    final rows = await _client
        .from('masjid_duties')
        .select()
        .eq('tenant_id', tenantId)
        .gte('duty_date', masjidDateStr(from))
        .lte('duty_date', masjidDateStr(to))
        .order('duty_date')
        .withNetworkTimeout();
    return (rows as List)
        .map((r) => MasjidDuty.fromJson(r as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<MasjidDuty> saveDuty(MasjidDuty duty) async {
    final payload = duty.toInsertJson();
    final row = duty.id.isEmpty
        ? await _client
            .from('masjid_duties')
            .insert(payload)
            .select()
            .single()
            .withNetworkTimeout()
        : await _client
            .from('masjid_duties')
            .update(payload)
            .eq('id', duty.id)
            .eq('tenant_id', duty.tenantId)
            .select()
            .single()
            .withNetworkTimeout();
    return MasjidDuty.fromJson(row);
  }

  @override
  Future<void> deleteDuty(
      {required String tenantId, required String dutyId}) async {
    await _client
        .from('masjid_duties')
        .delete()
        .eq('id', dutyId)
        .eq('tenant_id', tenantId)
        .withNetworkTimeout();
  }

  @override
  Future<List<KhutbahEntry>> khutbah({required String tenantId}) async {
    final rows = await _client
        .from('masjid_khutbah')
        .select()
        .eq('tenant_id', tenantId)
        .order('khutbah_date', ascending: false)
        .limit(60)
        .withNetworkTimeout();
    return (rows as List)
        .map((r) => KhutbahEntry.fromJson(r as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<KhutbahEntry> saveKhutbah(KhutbahEntry entry) async {
    final payload = entry.toInsertJson();
    final row = entry.id.isEmpty
        ? await _client
            .from('masjid_khutbah')
            .insert(payload)
            .select()
            .single()
            .withNetworkTimeout()
        : await _client
            .from('masjid_khutbah')
            .update(payload)
            .eq('id', entry.id)
            .eq('tenant_id', entry.tenantId)
            .select()
            .single()
            .withNetworkTimeout();
    return KhutbahEntry.fromJson(row);
  }

  @override
  Future<void> deleteKhutbah(
      {required String tenantId, required String entryId}) async {
    await _client
        .from('masjid_khutbah')
        .delete()
        .eq('id', entryId)
        .eq('tenant_id', tenantId)
        .withNetworkTimeout();
  }
}

/// Map server errors to clear Urdu (pure, unit-tested).
String masjidErrorUrdu(Object error) {
  final s = error.toString();
  if (s.contains('permission') || s.contains('42501')) {
    return 'مسجد کے انتظام کی اجازت نہیں ہے';
  }
  return 'محفوظ نہیں ہو سکا — انٹرنیٹ چیک کر کے دوبارہ کوشش کریں';
}
