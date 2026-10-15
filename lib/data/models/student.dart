/// طالب علم کا ماڈل (Supabase)
/// Student model — maps to the public.students table

import 'attendance_status.dart';

/// Full student model backed by Supabase.
/// Used by [StudentRepository] and all real providers.
///
/// [tenantId] is the multi-tenant owner (public.tenants). It is required:
/// every query and insert must be scoped to it (Phase 2 SaaS).
/// `fromJson` also accepts the legacy `madrasa_id` key so old
/// SharedPreferences caches keep decoding during the migration.
class Student {
  final String id;
  final String tenantId;
  final String rollNo;
  final String name;
  final String fatherName;
  final String darjaId;
  final String darjaName; // joined from public.darjas
  final String classId;
  final String className; // joined from public.classes
  /// Class section (الف/ب/ج/د); '' when not assigned. Persisted to
  /// public.students.section (migration 052).
  final String section;

  /// Lifecycle: 'active' | 'left' | 'transferred' | 'graduated'.
  /// [isActive] mirrors (status == 'active') and remains the query flag.
  final String status;
  final String? parentUserId;
  final String? dateOfBirth;
  final String? dateOfAdmit;
  final String? phone;
  final String? address;
  final String? photoUrl;
  final bool isActive;

  // Transient — populated by AttendanceRepository when loading class list
  final AttendanceStatus attendanceStatus;

  /// Canonical lifecycle values (public.students.status check constraint).
  static const String statusActive = 'active';
  static const String statusLeft = 'left';
  static const String statusTransferred = 'transferred';
  static const String statusGraduated = 'graduated';

  const Student({
    required this.id,
    required this.tenantId,
    required this.rollNo,
    required this.name,
    required this.fatherName,
    required this.darjaId,
    required this.darjaName,
    required this.classId,
    required this.className,
    this.section = '',
    this.status = statusActive,
    this.parentUserId,
    this.dateOfBirth,
    this.dateOfAdmit,
    this.phone,
    this.address,
    this.photoUrl,
    this.isActive = true,
    this.attendanceStatus = AttendanceStatus.present,
  });

  /// Build from a Supabase row.
  /// Pass [selectWithJoin: true] when the query includes
  /// `.select('*, darjas(name), classes(name)')`.
  factory Student.fromJson(Map<String, dynamic> json) {
    final status = json['status'] as String? ?? statusActive;
    return Student(
      id: json['id'] as String,
      tenantId: (json['tenant_id'] ?? json['madrasa_id'] ?? '') as String,
      rollNo: json['roll_no'] as String? ?? '',
      name: json['name'] as String,
      fatherName: json['father_name'] as String,
      darjaId: json['darja_id'] as String? ?? '',
      darjaName: (json['darjas'] as Map?)?['name'] as String? ?? '',
      classId: json['class_id'] as String? ?? '',
      className: (json['classes'] as Map?)?['name'] as String? ?? '',
      section: json['section'] as String? ?? '',
      status: status,
      parentUserId: json['parent_user_id'] as String?,
      dateOfBirth: json['date_of_birth'] as String?,
      dateOfAdmit: json['date_of_admit'] as String?,
      phone: json['phone'] as String?,
      address: json['address'] as String?,
      photoUrl: json['photo_url'] as String?,
      isActive: json['is_active'] as bool? ?? status == statusActive,
    );
  }

  /// Serialise for INSERT / UPDATE (excludes generated/read-only cols).
  Map<String, dynamic> toJson() => {
        'tenant_id': tenantId,
        'roll_no': rollNo,
        'name': name,
        'father_name': fatherName,
        'darja_id': darjaId,
        'class_id': classId,
        'section': section,
        'status': status,
        'parent_user_id': parentUserId,
        'date_of_birth': dateOfBirth,
        'date_of_admit': dateOfAdmit,
        'phone': phone,
        'address': address,
        'photo_url': photoUrl,
        'is_active': isActive,
      };

  /// Urdu label for the lifecycle status.
  String get statusLabel => switch (status) {
        statusLeft => 'رخصت',
        statusTransferred => 'منتقل',
        statusGraduated => 'فارغ التحصیل',
        _ => 'فعال',
      };

  Student copyWith({
    String? rollNo,
    String? name,
    String? fatherName,
    String? darjaId,
    String? darjaName,
    String? classId,
    String? className,
    String? section,
    String? status,
    String? parentUserId,
    String? dateOfBirth,
    String? dateOfAdmit,
    String? phone,
    String? address,
    String? photoUrl,
    bool? isActive,
    AttendanceStatus? attendanceStatus,
  }) {
    return Student(
      id: id,
      tenantId: tenantId,
      rollNo: rollNo ?? this.rollNo,
      name: name ?? this.name,
      fatherName: fatherName ?? this.fatherName,
      darjaId: darjaId ?? this.darjaId,
      darjaName: darjaName ?? this.darjaName,
      classId: classId ?? this.classId,
      className: className ?? this.className,
      section: section ?? this.section,
      status: status ?? this.status,
      parentUserId: parentUserId ?? this.parentUserId,
      dateOfBirth: dateOfBirth ?? this.dateOfBirth,
      dateOfAdmit: dateOfAdmit ?? this.dateOfAdmit,
      phone: phone ?? this.phone,
      address: address ?? this.address,
      photoUrl: photoUrl ?? this.photoUrl,
      isActive: isActive ?? this.isActive,
      attendanceStatus: attendanceStatus ?? this.attendanceStatus,
    );
  }

  /// Initials for avatar placeholder (works with Urdu names).
  String get initials {
    final words = name.trim().split(RegExp(r'\s+'));
    if (words.length >= 2) return '${words[0][0]}${words[1][0]}';
    return name.isNotEmpty ? name[0] : '?';
  }

  @override
  String toString() =>
      'Student(id: $id, name: $name, roll: $rollNo, class: $className)';
}
