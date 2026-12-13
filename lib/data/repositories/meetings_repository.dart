/// اجلاس و فارغ التحصیل ریپوزیٹری
/// Meetings + alumni repository (Phase 15d, migration 078).
/// Direct Supabase writes, RLS-enforced; editing requires
/// connectivity, stated in the UI.
library;

import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../../core/services/supabase_service.dart';
import '../../core/utils/network_timeout.dart';
import '../../core/utils/paged_query.dart';
import '../models/meetings.dart';

abstract class IMeetingsRepository {
  Future<List<Meeting>> listMeetings({required String tenantId});
  Future<Meeting> saveMeeting(Meeting meeting);
  Future<void> deleteMeeting({
    required String tenantId,
    required String meetingId,
  });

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
    return fetchAllPages(
      (from, to) => _client
          .from('meetings')
          .select()
          .eq('tenant_id', tenantId)
          .order('meeting_at', ascending: false)
          .order('id')
          .range(from, to),
      Meeting.fromJson,
      maxRows: 200,
    );
  }

  @override
  Future<Meeting> saveMeeting(Meeting meeting) async {
    // SYNC-H6: a new meeting gets a CLIENT-generated id and is
    // upserted on it. Previously the server generated the id on
    // insert, so a timeout (row committed, response lost) followed
    // by a retry inserted a duplicate meeting. Now the timeout
    // retry below re-upserts the same id — one row, honest result.
    // RLS still gates both paths (078 insert/update policies both
    // require meetings.manage).
    final id = meeting.id.isEmpty ? const Uuid().v4() : meeting.id;
    final payload = {
      ...meeting.toInsertJson(),
      'id': id,
      'created_by': _client.auth.currentUser?.id,
    };
    Future<dynamic> call() => meeting.id.isEmpty
        ? _client
            .from('meetings')
            .upsert(payload, onConflict: 'id')
            .select()
            .single()
            .withNetworkTimeout()
        : _client
            .from('meetings')
            .update(payload)
            .eq('id', meeting.id)
            .eq('tenant_id', meeting.tenantId)
            .select()
            .single()
            .withNetworkTimeout();
    dynamic row;
    try {
      row = await call();
    } on TimeoutException {
      row = await call(); // same id — dedupes, never duplicates
    }
    return Meeting.fromJson(row as Map<String, dynamic>);
  }

  @override
  Future<void> deleteMeeting({
    required String tenantId,
    required String meetingId,
  }) async {
    await _client
        .from('meetings')
        .delete()
        .eq('id', meetingId)
        .eq('tenant_id', tenantId)
        .withNetworkTimeout();
  }

  @override
  Future<Map<String, AlumniProfile>> alumniProfiles({
    required String tenantId,
  }) async {
    final profiles = await fetchAllPages(
      (from, to) => _client
          .from('alumni_profiles')
          .select()
          .eq('tenant_id', tenantId)
          .order('id')
          .range(from, to),
      AlumniProfile.fromJson,
    );
    final out = <String, AlumniProfile>{};
    for (final p in profiles) {
      out[p.studentId] = p;
    }
    return out;
  }

  @override
  Future<void> saveAlumniProfile(AlumniProfile profile) async {
    await _client
        .from('alumni_profiles')
        .upsert(profile.toUpsertJson(), onConflict: 'tenant_id,student_id')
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
