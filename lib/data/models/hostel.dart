/// دارالاقامہ ماڈل
/// Hostel models (Phase 15b, migration 076).
library;

import '../../core/utils/json_parse.dart';

/// کمرہ — a hostel room.
class HostelRoom {
  final String id;
  final String tenantId;
  final String name;
  final String? block;
  final String? floor;
  final int capacity;
  final String? notes;

  const HostelRoom({
    required this.id,
    required this.tenantId,
    required this.name,
    this.block,
    this.floor,
    this.capacity = 0,
    this.notes,
  });

  factory HostelRoom.fromJson(Map<String, dynamic> j) => HostelRoom(
        id: jsonString(j['id']),
        tenantId: jsonString(j['tenant_id']),
        name: jsonString(j['name']),
        block: jsonStringOrNull(j['block']),
        floor: jsonStringOrNull(j['floor']),
        capacity: jsonInt(j['capacity'], 0),
        notes: jsonStringOrNull(j['notes']),
      );

  Map<String, dynamic> toInsertJson() => {
        if (id.isNotEmpty) 'id': id,
        'tenant_id': tenantId,
        'name': name,
        'block': block,
        'floor': floor,
        'capacity': capacity,
        'notes': notes,
      };

  /// «بلاک الف • منزل 2» — empty parts omitted.
  String get locationLabel => [
        if (block != null && block!.trim().isNotEmpty) 'بلاک ${block!.trim()}',
        if (floor != null && floor!.trim().isNotEmpty) 'منزل ${floor!.trim()}',
      ].join(' • ');
}

/// رہائش — a student's allocation to a room/bed.
class HostelAllocation {
  final String id;
  final String tenantId;
  final String roomId;
  final String studentId;
  final String? studentName;
  final String? bedNo;
  final DateTime allocatedOn;
  final DateTime? vacatedOn;

  const HostelAllocation({
    required this.id,
    required this.tenantId,
    required this.roomId,
    required this.studentId,
    this.studentName,
    this.bedNo,
    required this.allocatedOn,
    this.vacatedOn,
  });

  bool get isActive => vacatedOn == null;

  factory HostelAllocation.fromJson(Map<String, dynamic> j) {
    final student = j['students'];
    return HostelAllocation(
      id: jsonString(j['id']),
      tenantId: jsonString(j['tenant_id']),
      roomId: jsonString(j['room_id']),
      studentId: jsonString(j['student_id']),
      studentName: student is Map
          ? jsonStringOrNull(student['name'])
          : jsonStringOrNull(j['student_name']),
      bedNo: jsonStringOrNull(j['bed_no']),
      allocatedOn:
          DateTime.tryParse(jsonString(j['allocated_on'])) ?? DateTime.now(),
      vacatedOn: j['vacated_on'] != null
          ? DateTime.tryParse(jsonString(j['vacated_on']))
          : null,
    );
  }

  Map<String, dynamic> toInsertJson() => {
        'tenant_id': tenantId,
        'room_id': roomId,
        'student_id': studentId,
        'bed_no':
            (bedNo == null || bedNo!.trim().isEmpty) ? null : bedNo!.trim(),
        'allocated_on': hostelDateStr(allocatedOn),
      };
}

enum RollCallStatus { present, absent, onLeave }

extension RollCallStatusX on RollCallStatus {
  String get dbValue => switch (this) {
        RollCallStatus.present => 'present',
        RollCallStatus.absent => 'absent',
        RollCallStatus.onLeave => 'on_leave',
      };
  String get labelUr => switch (this) {
        RollCallStatus.present => 'موجود',
        RollCallStatus.absent => 'غیر حاضر',
        RollCallStatus.onLeave => 'چھٹی پر',
      };
  static RollCallStatus fromDb(String? v) => switch (v) {
        'absent' => RollCallStatus.absent,
        'on_leave' => RollCallStatus.onLeave,
        _ => RollCallStatus.present,
      };
}

/// رات کی حاضری — one student's night roll-call mark.
class HostelRollCall {
  final String tenantId;
  final String roomId;
  final String studentId;
  final DateTime rollDate;
  final RollCallStatus status;
  final String? markedBy;

  const HostelRollCall({
    required this.tenantId,
    required this.roomId,
    required this.studentId,
    required this.rollDate,
    required this.status,
    this.markedBy,
  });

  factory HostelRollCall.fromJson(Map<String, dynamic> j) => HostelRollCall(
        tenantId: jsonString(j['tenant_id']),
        roomId: jsonString(j['room_id']),
        studentId: jsonString(j['student_id']),
        rollDate:
            DateTime.tryParse(jsonString(j['roll_date'])) ?? DateTime.now(),
        status: RollCallStatusX.fromDb(jsonStringOrNull(j['status'])),
        markedBy: jsonStringOrNull(j['marked_by']),
      );

  Map<String, dynamic> toUpsertJson() => {
        'tenant_id': tenantId,
        'room_id': roomId,
        'student_id': studentId,
        'roll_date': hostelDateStr(rollDate),
        'status': status.dbValue,
        if (markedBy != null) 'marked_by': markedBy,
      };
}

String hostelDateStr(DateTime d) => '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// Occupancy math for one room (pure, unit-tested).
class RoomOccupancy {
  final HostelRoom room;
  final List<HostelAllocation> active;
  const RoomOccupancy({required this.room, required this.active});

  int get occupied => active.length;
  int get free => room.capacity - occupied;
  bool get isFull => free <= 0;
  double get fraction =>
      room.capacity <= 0 ? 0 : (occupied / room.capacity).clamp(0, 1);
}

/// Group active allocations by room (pure).
Map<String, List<HostelAllocation>> allocationsByRoom(
    List<HostelAllocation> allocations) {
  final out = <String, List<HostelAllocation>>{};
  for (final a in allocations.where((a) => a.isActive)) {
    out.putIfAbsent(a.roomId, () => []).add(a);
  }
  return out;
}
