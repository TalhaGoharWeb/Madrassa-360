/// اجلاس و فارغ التحصیل ریپوزیٹری
/// Meetings + alumni repository (Phase 15d, migration 078).
/// Direct Supabase writes, RLS-enforced; editing requires
/// connectivity, stated in the UI.
library;

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/services/supabase_service.dart';
import '../../core/utils/network_timeout.dart';
import '../models/meetings.dart';

abstract class IMeetingsRepository {
  Future<List<Meeting>> listMeetings({required String tenantId});
  Future<Meeting> saveMeeting(Meeting meeting);
  Future<void> deleteMeeting(
      {required String tenantId, required String meetingId});

  /// Alumni extras keyed by studentId.
  Future<Map<String, AlumniProfile>> alumniProfiles({required String tenantId});
  Future<void> saveAlumniProfile(AlumniProfile profile);
}

class MeetingsRepository implements IMeetingsRepository {
  MeetingsRepository({SupabaseClient? client}) : _clientOverride = client;

  final SupabaseClient? _clientOverride;
  SupabaseClient get _client => _clientOverride ?? SupabaseService.client;

  @override
  Future<List<Meeting>> listMeetings({required String tenantId}) async {
    final rows = await _client
        .from('meetings')
        .select()
        .eq('tenant_id', tenantId)
        .order('meeting_at', ascending: false)
        .limit(200)
        .withNetworkTimeout();
    return (rows as List)
        .map((r) => Meeting.fromJson(r as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<Meeting> saveMeeting(Meeting meeting) async {
    final payload = {
      ...meeting.toInsertJson(),
      'created_by': _client.auth.currentUser?.id,
    };
    final row = meeting.id.isEmpty
        ? await _client
            .from('meetings')
            .insert(payload)
            .select()
            .single()
            .withNetworkTimeout()
        : await _client
            .from('meetings')
            .update(payload)
            .eq('id', meeting.id)
            .eq('tenant_id', meeting.tenantId)
            .select()
            .single()
            .withNetworkTimeout();
    return Meeting.fromJson(row);
  }

  @override
  Future<void> deleteMeeting(
      {required String tenantId, required String meetingId}) async {
    await _client
        .from('meetings')
        .delete()
        .eq('id', meetingId)
        .eq('tenant_id', tenantId)
        .withNetworkTimeout();
  }

  @override
  Future<Map<String, AlumniProfile>> alumniProfiles(
      {required String tenantId}) async {
    final rows = await _client
        .from('alumni_profiles')
        .select()
        .eq('tenant_id', tenantId)
        .withNetworkTimeout();
    final out = <String, AlumniProfile>{};
    for (final r in rows as List) {
      final p = AlumniProfile.fromJson(r as Map<String, dynamic>);
      out[p.studentId] = p;
    }
    return out;
  }

  @override
  Future<void> saveAlumniProfile(AlumniProfile profile) async {
    await _client
        .from('alumni_profiles')
        .upsert(
          profile.toUpsertJson(),
          onConflict: 'tenant_id,student_id',
        )
        .withNetworkTimeout();
  }
}

/// Map server errors to clear Urdu (pure, unit-tested).
String meetingsErrorUrdu(Object error) {
  final s = error.toString();
  if (s.contains('permission') || s.contains('42501')) {
    return 'اس کی اجازت نہیں ہے';
  }
  return 'محفوظ نہیں ہو سکا — انٹرنیٹ چیک کر کے دوبارہ کوشش کریں';
}
