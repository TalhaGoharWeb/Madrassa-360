/// طالب علم کا ماڈل (Supabase)
/// Student model — maps to the public.students table

import 'attendance_status.dart';
import 'custom_field.dart' show decodeCustomValues;

/// Full student model backed by Supabase.
/// Used by [StudentRepository] and all real providers.
///
/// [tenantId] is the multi-tenant owner (public.tenants). It is required:
/// every query and insert must be scoped to it (Phase 2 SaaS).
/// `fromJson` also accepts the legacy `madrasa_id` key so old
/// SharedPreferences caches keep decoding during the migration.
///
/// Phase 14d admission fields (migration 071) are all optional:
/// B-form/CNICs, mother/guardian particulars, present/permanent
/// addresses, previous education, office-use fee rates and the
/// documents-received checklist. The legacy [address] column is
/// retained and mirrored from [presentAddress] so older screens and
/// clients keep reading a sensible value.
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

  /// Guardian contact number (form label «فون نمبر», profile shows
  /// «والد کا فون» — phase 13b). WhatsApp messages use this unless
  /// [whatsappNo] is recorded separately.
  final String? phone;

  /// Legacy address column — mirrored from [presentAddress] on save
  /// (phase 14d) so pre-071 readers keep working.
  final String? address;
  final String? photoUrl;
  final bool isActive;

  // ── Phase 14d admission fields (migration 071) ────────────────
  final String? bFormNo;
  final String? fatherCnic;
  final String? motherName;
  final String? motherCnic;
  final String? fatherOccupation;
  final String? guardianName;
  final String? guardianRelation;
  final String? guardianCnic;
  final String? presentAddress;
  final String? permanentAddress;
  final String? district;
  final String? whatsappNo;
  final String? previousEducation;
  final String? previousInstitution;
  final String? previousDuration;

  /// Class/darja sought at admission (مطلوبہ درجہ); the allotted
  /// class stays [classId]/[darjaId].
  final String? desiredClass;

  /// Family number (خاندان نمبر), office use.
  final String? familyNo;

  /// Fee rates recorded on the admission form (rupees). Actual
  /// collection rides fees/invoices — these are the agreed rates.
  final double? admissionFee;
  final double? monthlyFee;

  /// Tenant-defined custom field values (phase 14g, migration
  /// 074), keyed by definition id. Rides the envelope whole.
  final Map<String, dynamic> customValues;

  /// Documents checklist (درکار کوائف) received state.
  final bool docFatherCnicReceived;
  final bool docBFormReceived;
  final bool docPreviousCertificateReceived;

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
    this.bFormNo,
    this.fatherCnic,
    this.motherName,
    this.motherCnic,
    this.fatherOccupation,
    this.guardianName,
    this.guardianRelation,
    this.guardianCnic,
    this.presentAddress,
    this.permanentAddress,
    this.district,
    this.whatsappNo,
    this.previousEducation,
    this.previousInstitution,
    this.previousDuration,
    this.desiredClass,
    this.familyNo,
    this.admissionFee,
    this.monthlyFee,
    this.customValues = const {},
    this.docFatherCnicReceived = false,
    this.docBFormReceived = false,
    this.docPreviousCertificateReceived = false,
    this.attendanceStatus = AttendanceStatus.present,
  });

  /// Present address with legacy fallback: pre-071 rows only carry
  /// [address].
  String? get effectivePresentAddress => presentAddress ?? address;

  /// WhatsApp number: the dedicated field when recorded, else the
  /// guardian contact [phone].
  String? get effectiveWhatsappNo =>
      (whatsappNo != null && whatsappNo!.trim().isNotEmpty)
          ? whatsappNo
          : phone;

  static String? _s(dynamic v) {
    if (v == null) return null;
    final s = v.toString().trim();
    return s.isEmpty ? null : s;
  }

  static double? _n(dynamic v) {
    if (v == null) return null;
    if (v is num) return v.toDouble();
    return double.tryParse(v.toString());
  }

  static bool _b(dynamic v) => v == true || v == 1 || v == 'true';

  /// Build from a Supabase row.
  /// Pass [selectWithJoin: true] when the query includes
  /// `.select('*, darjas!students_darja_id_fkey(name), classes!students_class_id_fkey(name)')`
  /// (FK hints required — 087 composite FKs make bare embeds ambiguous).
  factory Student.fromJson(Map<String, dynamic> json) {
    final status = json['status'] as String? ?? statusActive;
    final legacyAddress = _s(json['address']);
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
      address: legacyAddress,
      photoUrl: json['photo_url'] as String?,
      isActive: json['is_active'] as bool? ?? status == statusActive,
      bFormNo: _s(json['b_form_no']),
      fatherCnic: _s(json['father_cnic']),
      motherName: _s(json['mother_name']),
      motherCnic: _s(json['mother_cnic']),
      fatherOccupation: _s(json['father_occupation']),
      guardianName: _s(json['guardian_name']),
      guardianRelation: _s(json['guardian_relation']),
      guardianCnic: _s(json['guardian_cnic']),
      // Pre-071 rows: the legacy address IS the present address.
      presentAddress: _s(json['present_address']) ?? legacyAddress,
      permanentAddress: _s(json['permanent_address']),
      district: _s(json['district']),
      whatsappNo: _s(json['whatsapp_no']),
      previousEducation: _s(json['previous_education']),
      previousInstitution: _s(json['previous_institution']),
      previousDuration: _s(json['previous_duration']),
      desiredClass: _s(json['desired_class']),
      familyNo: _s(json['family_no']),
      admissionFee: _n(json['admission_fee']),
      monthlyFee: _n(json['monthly_fee']),
      customValues: decodeCustomValues(json['custom_values']),
      docFatherCnicReceived: _b(json['doc_father_cnic_received']),
      docBFormReceived: _b(json['doc_b_form_received']),
      docPreviousCertificateReceived:
          _b(json['doc_previous_certificate_received']),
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
        // Legacy mirror: pre-071 readers see the present address.
        'address': presentAddress ?? address,
        'photo_url': photoUrl,
        'is_active': isActive,
        'b_form_no': bFormNo,
        'father_cnic': fatherCnic,
        'mother_name': motherName,
        'mother_cnic': motherCnic,
        'father_occupation': fatherOccupation,
        'guardian_name': guardianName,
        'guardian_relation': guardianRelation,
        'guardian_cnic': guardianCnic,
        'present_address': presentAddress,
        'permanent_address': permanentAddress,
        'district': district,
        'whatsapp_no': whatsappNo,
        'previous_education': previousEducation,
        'previous_institution': previousInstitution,
        'previous_duration': previousDuration,
        'desired_class': desiredClass,
        'family_no': familyNo,
        'admission_fee': admissionFee,
        'monthly_fee': monthlyFee,
        'custom_values': customValues,
        'doc_father_cnic_received': docFatherCnicReceived,
        'doc_b_form_received': docBFormReceived,
        'doc_previous_certificate_received': docPreviousCertificateReceived,
      };

  /// Urdu label for the lifecycle status.
  String get statusLabel => switch (status) {
        statusLeft => 'رخصت',
        statusTransferred => 'منتقل',
        statusGraduated => 'فارغ التحصیل',
        _ => 'فعال',
      };

  /// Sentinel distinguishing "argument omitted" from "set to null"
  /// for nullable fields — clearing a field in the edit form must
  /// actually clear it (the old `?? this.field` shape could not).
  static const Object _unset = Object();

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
    Object? parentUserId = _unset,
    Object? dateOfBirth = _unset,
    Object? dateOfAdmit = _unset,
    Object? phone = _unset,
    Object? address = _unset,
    Object? photoUrl = _unset,
    bool? isActive,
    Object? bFormNo = _unset,
    Object? fatherCnic = _unset,
    Object? motherName = _unset,
    Object? motherCnic = _unset,
    Object? fatherOccupation = _unset,
    Object? guardianName = _unset,
    Object? guardianRelation = _unset,
    Object? guardianCnic = _unset,
    Object? presentAddress = _unset,
    Object? permanentAddress = _unset,
    Object? district = _unset,
    Object? whatsappNo = _unset,
    Object? previousEducation = _unset,
    Object? previousInstitution = _unset,
    Object? previousDuration = _unset,
    Object? desiredClass = _unset,
    Object? familyNo = _unset,
    Object? admissionFee = _unset,
    Object? monthlyFee = _unset,
    Map<String, dynamic>? customValues,
    bool? docFatherCnicReceived,
    bool? docBFormReceived,
    bool? docPreviousCertificateReceived,
    AttendanceStatus? attendanceStatus,
  }) {
    String? s(Object? v, String? current) =>
        identical(v, _unset) ? current : v as String?;
    double? n(Object? v, double? current) =>
        identical(v, _unset) ? current : (v as num?)?.toDouble();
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
      parentUserId: s(parentUserId, this.parentUserId),
      dateOfBirth: s(dateOfBirth, this.dateOfBirth),
      dateOfAdmit: s(dateOfAdmit, this.dateOfAdmit),
      phone: s(phone, this.phone),
      address: s(address, this.address),
      photoUrl: s(photoUrl, this.photoUrl),
      isActive: isActive ?? this.isActive,
      bFormNo: s(bFormNo, this.bFormNo),
      fatherCnic: s(fatherCnic, this.fatherCnic),
      motherName: s(motherName, this.motherName),
      motherCnic: s(motherCnic, this.motherCnic),
      fatherOccupation: s(fatherOccupation, this.fatherOccupation),
      guardianName: s(guardianName, this.guardianName),
      guardianRelation: s(guardianRelation, this.guardianRelation),
      guardianCnic: s(guardianCnic, this.guardianCnic),
      presentAddress: s(presentAddress, this.presentAddress),
      permanentAddress: s(permanentAddress, this.permanentAddress),
      district: s(district, this.district),
      whatsappNo: s(whatsappNo, this.whatsappNo),
      previousEducation: s(previousEducation, this.previousEducation),
      previousInstitution: s(previousInstitution, this.previousInstitution),
      previousDuration: s(previousDuration, this.previousDuration),
      desiredClass: s(desiredClass, this.desiredClass),
      familyNo: s(familyNo, this.familyNo),
      admissionFee: n(admissionFee, this.admissionFee),
      monthlyFee: n(monthlyFee, this.monthlyFee),
      customValues: customValues ?? this.customValues,
      docFatherCnicReceived:
          docFatherCnicReceived ?? this.docFatherCnicReceived,
      docBFormReceived: docBFormReceived ?? this.docBFormReceived,
      docPreviousCertificateReceived:
          docPreviousCertificateReceived ?? this.docPreviousCertificateReceived,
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
