/// دارالاقامہ — پروائیڈرز
/// Hostel providers (Phase 15b). Every provider bails out (empty
/// result) when [currentTenantIdProvider] is null — the client
/// never queries unscoped. Reads go through [IHostelRepository];
/// RLS is the server-side enforcement.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/services/tenant_context.dart';
import '../data/models/hostel.dart';
import '../data/repositories/hostel_repository.dart';

final hostelRepositoryProvider = Provider<IHostelRepository>(
  (ref) => HostelRepository(),
);

/// Rooms with occupancy, name-ordered.
final hostelRoomsProvider = FutureProvider<List<RoomOccupancy>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];
  final repo = ref.watch(hostelRepositoryProvider);
  final rooms = await repo.listRooms(tenantId: tenantId);
  final allocations = await repo.activeAllocations(tenantId: tenantId);
  final byRoom = allocationsByRoom(allocations);
  return [
    for (final room in rooms)
      RoomOccupancy(room: room, active: byRoom[room.id] ?? const []),
  ];
});

/// Active allocations tenant-wide (allocate-picker exclusion set).
final hostelActiveAllocationsProvider =
    FutureProvider<List<HostelAllocation>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];
  return ref
      .watch(hostelRepositoryProvider)
      .activeAllocations(tenantId: tenantId);
});

/// Parameters for one room+date roll-call query.
class RollCallParams {
  final String roomId;
  final DateTime date;
  const RollCallParams({required this.roomId, required this.date});

  @override
  bool operator ==(Object other) =>
      other is RollCallParams &&
      other.roomId == roomId &&
      hostelDateStr(other.date) == hostelDateStr(date);

  @override
  int get hashCode => Object.hash(roomId, hostelDateStr(date));
}

final hostelRollCallsProvider = FutureProvider.autoDispose
    .family<Map<String, HostelRollCall>, RollCallParams>((ref, params) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const {};
  return ref.watch(hostelRepositoryProvider).rollCallsForRoomDate(
        tenantId: tenantId,
        roomId: params.roomId,
        date: params.date,
      );
});

/// Parent view: one child's active allocation + room (read-only).
final parentHostelProvider = FutureProvider.autoDispose
    .family<({HostelAllocation allocation, HostelRoom? room})?, String>(
        (ref, studentId) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return null;
  final repo = ref.watch(hostelRepositoryProvider);
  final allocation =
      await repo.allocationForStudent(tenantId: tenantId, studentId: studentId);
  if (allocation == null) return null;
  final rooms = await repo.listRooms(tenantId: tenantId);
  HostelRoom? room;
  for (final r in rooms) {
    if (r.id == allocation.roomId) room = r;
  }
  return (allocation: allocation, room: room);
});
