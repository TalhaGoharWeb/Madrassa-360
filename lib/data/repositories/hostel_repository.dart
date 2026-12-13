/// دارالاقامہ ریپوزیٹری
/// Hostel repository (Phase 15b, migration 076).
///
/// WRITE PATH — direct Supabase writes, RLS-enforced (067/073
/// pattern): hostel is not a sync_apply entity. Roll-call upserts
/// on UNIQUE(tenant_id, room_id, student_id, roll_date), so saves
/// are idempotent and retryable; failures throw the real error —
/// never fake success. Consequence, stated in the UI: managing
/// rooms/allocations and roll-call require connectivity.
///
/// Structural guards live server-side (076): one active allocation
/// per student, one per room+bed, capacity trigger. The client
/// maps those violations to clear Urdu messages.
library;

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/services/supabase_service.dart';
import '../../core/utils/network_timeout.dart';
import '../../core/utils/paged_query.dart';
import '../models/hostel.dart';

abstract class IHostelRepository {
  Future<List<HostelRoom>> listRooms({required String tenantId});
  Future<HostelRoom> saveRoom(HostelRoom room);
  Future<void> deleteRoom({required String tenantId, required String roomId});

  /// Active allocations tenant-wide, with student names.
  Future<List<HostelAllocation>> activeAllocations({required String tenantId});

  /// One student's active allocation (parent view), or null.
  Future<HostelAllocation?> allocationForStudent({
    required String tenantId,
    required String studentId,
  });

  Future<HostelAllocation> allocate(HostelAllocation allocation);
  Future<void> vacate({
    required String tenantId,
    required String allocationId,
    required DateTime vacatedOn,
  });

  /// Roll-call marks for one room+date, keyed by studentId.
  Future<Map<String, HostelRollCall>> rollCallsForRoomDate({
    required String tenantId,
    required String roomId,
    required DateTime date,
  });

  /// Bulk upsert roll-call marks (idempotent).
  Future<void> saveRollCalls(List<HostelRollCall> marks);
}

class HostelRepository implements IHostelRepository {
  HostelRepository({SupabaseClient? client}) : _clientOverride = client;

  final SupabaseClient? _clientOverride;
  SupabaseClient get _client => _clientOverride ?? SupabaseService.client;

  @override
  Future<List<HostelRoom>> listRooms({required String tenantId}) async {
    return fetchAllPages(
      (from, to) => _client
          .from('hostel_rooms')
          .select()
          .eq('tenant_id', tenantId)
          .order('name')
          .order('id')
          .range(from, to),
      HostelRoom.fromJson,
    );
  }

  @override
  Future<HostelRoom> saveRoom(HostelRoom room) async {
    final payload = room.toInsertJson();
    final row = room.id.isEmpty
        ? await _client
            .from('hostel_rooms')
            .insert(payload)
            .select()
            .single()
            .withNetworkTimeout()
        : await _client
            .from('hostel_rooms')
            .update(payload)
            .eq('id', room.id)
            .eq('tenant_id', room.tenantId)
            .select()
            .single()
            .withNetworkTimeout();
    return HostelRoom.fromJson(row);
  }

  @override
  Future<void> deleteRoom(
      {required String tenantId, required String roomId}) async {
    await _client
        .from('hostel_rooms')
        .delete()
        .eq('id', roomId)
        .eq('tenant_id', tenantId)
        .withNetworkTimeout();
  }

  @override
  Future<List<HostelAllocation>> activeAllocations(
      {required String tenantId}) async {
    return fetchAllPages(
      (from, to) => _client
          .from('hostel_allocations')
          .select('*, students(name)')
          .eq('tenant_id', tenantId)
          .isFilter('vacated_on', null)
          .order('allocated_on')
          .order('id')
          .range(from, to),
      HostelAllocation.fromJson,
    );
  }

  @override
  Future<HostelAllocation?> allocationForStudent({
    required String tenantId,
    required String studentId,
  }) async {
    final rows = await _client
        .from('hostel_allocations')
        .select('*, students(name)')
        .eq('tenant_id', tenantId)
        .eq('student_id', studentId)
        .isFilter('vacated_on', null)
        .limit(1)
        .withNetworkTimeout();
    final list = rows as List;
    if (list.isEmpty) return null;
    return HostelAllocation.fromJson(list.first as Map<String, dynamic>);
  }

  @override
  Future<HostelAllocation> allocate(HostelAllocation allocation) async {
    final row = await _client
        .from('hostel_allocations')
        .insert(allocation.toInsertJson())
        .select('*, students(name)')
        .single()
        .withNetworkTimeout();
    return HostelAllocation.fromJson(row);
  }

  @override
  Future<void> vacate({
    required String tenantId,
    required String allocationId,
    required DateTime vacatedOn,
  }) async {
    await _client
        .from('hostel_allocations')
        .update({'vacated_on': hostelDateStr(vacatedOn)})
        .eq('id', allocationId)
        .eq('tenant_id', tenantId)
        .withNetworkTimeout();
  }

  @override
  Future<Map<String, HostelRollCall>> rollCallsForRoomDate({
    required String tenantId,
    required String roomId,
    required DateTime date,
  }) async {
    final marks = await fetchAllPages(
      (from, to) => _client
          .from('hostel_roll_calls')
          .select()
          .eq('tenant_id', tenantId)
          .eq('room_id', roomId)
          .eq('roll_date', hostelDateStr(date))
          .order('id')
          .range(from, to),
      HostelRollCall.fromJson,
    );
    final out = <String, HostelRollCall>{};
    for (final m in marks) {
      out[m.studentId] = m;
    }
    return out;
  }

  @override
  Future<void> saveRollCalls(List<HostelRollCall> marks) async {
    if (marks.isEmpty) return;
    final uid = _client.auth.currentUser?.id;
    await _client.from('hostel_roll_calls').upsert(
      [
        for (final m in marks)
          {...m.toUpsertJson(), 'marked_by': m.markedBy ?? uid},
      ],
      onConflict: 'tenant_id,room_id,student_id,roll_date',
    ).withNetworkTimeout();
  }
}

/// Domain messages for the shared error mapper (Wave D: the old
/// copy-pasted hostelErrorUrdu is gone; screens pass this map to
/// sharedModuleErrorUrdu, which also logs).
const hostelDomainMessages = <String, String>{
  'hostel room is full': 'یہ کمرہ بھرا ہوا ہے — گنجائش پوری ہو چکی ہے',
  'ux_hostel_alloc_active_student': 'اس طالب علم کو پہلے سے کمرہ ملا ہوا ہے',
  'ux_hostel_alloc_active_bed': 'یہ بستر پہلے سے کسی اور کو ملا ہوا ہے',
};
