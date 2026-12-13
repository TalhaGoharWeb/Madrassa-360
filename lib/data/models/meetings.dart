/// اجلاس و فارغ التحصیل ماڈل
/// Meetings + alumni models (Phase 15d, migration 078). Alumni are
/// students with status 'graduated' (052) plus an alumni_profiles
/// row for year/darja/occupation/contact.
library;

/// اجلاس — one meeting log entry.
class Meeting {
  final String id;
  final String tenantId;
  final String title;
  final DateTime meetingAt;
  final String? attendees;
  final String? agenda;
  final String? decisions;

  const Meeting({
    required this.id,
    required this.tenantId,
    required this.title,
    required this.meetingAt,
    this.attendees,
    this.agenda,
    this.decisions,
  });

  bool get isUpcoming => meetingAt.isAfter(DateTime.now());

  factory Meeting.fromJson(Map<String, dynamic> j) => Meeting(
        id: j['id'] as String,
        tenantId: j['tenant_id'] as String? ?? '',
        title: j['title'] as String? ?? '',
        meetingAt:
            DateTime.tryParse(j['meeting_at'] as String? ?? '')?.toLocal() ??
                DateTime.now(),
        attendees: j['attendees'] as String?,
        agenda: j['agenda'] as String?,
        decisions: j['decisions'] as String?,
      );

  Map<String, dynamic> toInsertJson() => {
        if (id.isNotEmpty) 'id': id,
        'tenant_id': tenantId,
        'title': title,
        'meeting_at': meetingAt.toUtc().toIso8601String(),
        'attendees': _blank(attendees),
        'agenda': _blank(agenda),
        'decisions': _blank(decisions),
      };
}

String? _blank(String? v) => (v == null || v.trim().isEmpty) ? null : v.trim();

/// فارغ التحصیل کوائف — alumni extras for a graduated student.
class AlumniProfile {
  final String tenantId;
  final String studentId;
  final int? graduationYear;
  final String? darjaCompleted;
  final String? occupation;
  final String? contactPhone;
  final String? notes;

  const AlumniProfile({
    required this.tenantId,
    required this.studentId,
    this.graduationYear,
    this.darjaCompleted,
    this.occupation,
    this.contactPhone,
    this.notes,
  });

  factory AlumniProfile.fromJson(Map<String, dynamic> j) => AlumniProfile(
        tenantId: j['tenant_id'] as String? ?? '',
        studentId: j['student_id'] as String? ?? '',
        graduationYear: (j['graduation_year'] as num?)?.toInt(),
        darjaCompleted: j['darja_completed'] as String?,
        occupation: j['occupation'] as String?,
        contactPhone: j['contact_phone'] as String?,
        notes: j['notes'] as String?,
      );

  Map<String, dynamic> toUpsertJson() => {
        'tenant_id': tenantId,
        'student_id': studentId,
        'graduation_year': graduationYear,
        'darja_completed': _blank(darjaCompleted),
        'occupation': _blank(occupation),
        'contact_phone': _blank(contactPhone),
        'notes': _blank(notes),
      };
}

/// Alumni search filter (pure, unit-tested): matches name, father,
/// roll, darja, occupation or year against the query.
bool alumniMatches({
  required String name,
  required String fatherName,
  required String rollNo,
  String? darjaCompleted,
  String? occupation,
  int? graduationYear,
  required String query,
}) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return true;
  final hay = [
    name,
    fatherName,
    rollNo,
    darjaCompleted ?? '',
    occupation ?? '',
    graduationYear?.toString() ?? '',
  ].join(' ').toLowerCase();
  return q.split(RegExp(r'\s+')).every(hay.contains);
}
