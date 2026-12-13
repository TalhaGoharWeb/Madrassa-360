/// دارالاقامہ ماڈل
/// Hostel models (Phase 15b, migration 076).
library;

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
        id: j['id'] as String,
        tenantId: j['tenant_id'] as String? ?? '',
        name: j['name'] as String? ?? '',
        block: j['block'] as String?,
        floor: j['floor'] as String?,
        capacity: (j['capacity'] as num?)?.toInt() ?? 0,
        notes: j['notes'] as String?,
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
      id: j['id'] as String,
      tenantId: j['tenant_id'] as String? ?? '',
      roomId: j['room_id'] as String? ?? '',
      studentId: j['student_id'] as String? ?? '',
      studentName: student is Map
          ? student['name'] as String?
          : j['student_name'] as String?,
      bedNo: j['bed_no'] as String?,
      allocatedOn: DateTime.tryParse(j['allocated_on'] as String? ?? '') ??
          DateTime.now(),
      vacatedOn: j['vacated_on'] != null
          ? DateTime.tryParse(j['vacated_on'] as String)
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
        tenantId: j['tenant_id'] as String? ?? '',
        roomId: j['room_id'] as String? ?? '',
        studentId: j['student_id'] as String? ?? '',
        rollDate: DateTime.tryParse(j['roll_date'] as String? ?? '') ??
            DateTime.now(),
        status: RollCallStatusX.fromDb(j['status'] as String?),
        markedBy: j['marked_by'] as String?,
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
