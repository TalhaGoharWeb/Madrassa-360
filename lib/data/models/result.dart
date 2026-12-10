/// نتیجہ ماڈل (Supabase)
/// Result models — map to public.exams and public.results tables
///
/// Grading: [SubjectResult.grade] / [StudentResult.grade] read the
/// single shared scale in `grade_bands.dart` ([GradeBands.defaults]
/// unless a tenant's bands are passed via [gradeWith]). The per-tenant
/// override lives in `tenant_settings.grade_bands` (migration 058).
///
/// Publish state: [Exam.status] is the server-enforced publish
/// machine (migration 058) — `draft → published → locked`, one way.
/// Results of a draft exam are hidden from viewers (repository +
/// server RLS); a locked exam's marks cannot change anywhere.

import 'grade_bands.dart';

// ─────────────────────────────────────────────────────────────
// Subject result (one row in public.results)
// ─────────────────────────────────────────────────────────────

class SubjectResult {
  final String id;
  final String tenantId; // multi-tenant owner (public.tenants) — required
  final String examId;
  final String studentId;
  final String subject;
  final double marksObtained;
  final double totalMarks;

  const SubjectResult({
    required this.id,
    required this.tenantId,
    required this.examId,
    required this.studentId,
    required this.subject,
    required this.marksObtained,
    required this.totalMarks,
  });

  double get percentage =>
      totalMarks > 0 ? (marksObtained / totalMarks) * 100 : 0;

  /// Grade on the shared scale ([GradeBands.defaults] — the Urdu scale).
  /// For a tenant's configured bands use [gradeWith] instead.
  String get grade => GradeBands.defaults.gradeFor(percentage);

  /// Grade on the given tenant bands (see `gradeBandsProvider`).
  String gradeWith(GradeBands bands) => bands.gradeFor(percentage);

  factory SubjectResult.fromJson(Map<String, dynamic> json) {
    return SubjectResult(
      id: json['id'] as String,
      tenantId: (json['tenant_id'] ?? json['madrasa_id'] ?? '') as String,
      examId: json['exam_id'] as String,
      studentId: json['student_id'] as String,
      subject: json['subject'] as String,
      marksObtained: (json['marks_obtained'] as num).toDouble(),
      totalMarks: (json['total_marks'] as num).toDouble(),
    );
  }

  Map<String, dynamic> toJson() => {
        'tenant_id': tenantId,
        'exam_id': examId,
        'student_id': studentId,
        'subject': subject,
        'marks_obtained': marksObtained,
        'total_marks': totalMarks,
      };
}

// ─────────────────────────────────────────────────────────────
// Student exam result (aggregated from all subjects for one exam)
// ─────────────────────────────────────────────────────────────

class StudentResult {
  final String examId;
  final String examName;
  final String examDate;
  final String studentId;
  final String studentName;
  final String className;
  final List<SubjectResult> subjects;

  const StudentResult({
    required this.examId,
    required this.examName,
    required this.examDate,
    required this.studentId,
    required this.studentName,
    required this.className,
    required this.subjects,
  });

  double get totalObtained =>
      subjects.fold(0, (sum, s) => sum + s.marksObtained);
  double get totalMarks => subjects.fold(0, (sum, s) => sum + s.totalMarks);
  double get percentage =>
      totalMarks > 0 ? (totalObtained / totalMarks) * 100 : 0;

  /// Grade on the shared scale ([GradeBands.defaults] — the Urdu scale).
  /// For a tenant's configured bands use [gradeWith] instead.
  String get grade => GradeBands.defaults.gradeFor(percentage);

  /// Grade on the given tenant bands (see `gradeBandsProvider`).
  String gradeWith(GradeBands bands) => bands.gradeFor(percentage);
}

// ─────────────────────────────────────────────────────────────
// Exam header (one row in public.exams)
// ─────────────────────────────────────────────────────────────

/// Publish state machine (migration 058, server-enforced):
/// `draft → published → locked`, one way only. A draft exam's results
/// are hidden from viewers; a locked exam's marks cannot change.
/// New exams are always created `draft` (see `createExam`); the
/// server trigger rejects any other initial state and any transition
/// outside this machine, and requires `results.publish` for the
/// status change itself.
enum ExamStatus {
  draft,
  published,
  locked;

  String get value => name;

  /// Unknown / missing values degrade to [draft] (fail closed: an
  /// exam whose state cannot be read is never treated as published).
  static ExamStatus fromValue(String? value) => switch (value) {
        'published' => ExamStatus.published,
        'locked' => ExamStatus.locked,
        _ => ExamStatus.draft,
      };
}

class Exam {
  final String id;
  final String tenantId; // multi-tenant owner (public.tenants) — required
  final String name;
  final String? classId;
  final String examDate;
  final int totalMarks;
  final ExamStatus status;

  const Exam({
    required this.id,
    required this.tenantId,
    required this.name,
    this.classId,
    required this.examDate,
    required this.totalMarks,
    this.status = ExamStatus.draft,
  });

  Exam copyWith({
    String? id,
    String? tenantId,
    String? name,
    String? classId,
    String? examDate,
    int? totalMarks,
    ExamStatus? status,
  }) =>
      Exam(
        id: id ?? this.id,
        tenantId: tenantId ?? this.tenantId,
        name: name ?? this.name,
        classId: classId ?? this.classId,
        examDate: examDate ?? this.examDate,
        totalMarks: totalMarks ?? this.totalMarks,
        status: status ?? this.status,
      );

  factory Exam.fromJson(Map<String, dynamic> json) {
    return Exam(
      id: json['id'] as String,
      tenantId: (json['tenant_id'] ?? json['madrasa_id'] ?? '') as String,
      name: json['name'] as String,
      classId: json['class_id'] as String?,
      examDate: json['exam_date'] as String,
      totalMarks: json['total_marks'] as int,
      status: ExamStatus.fromValue(json['status'] as String?),
    );
  }

  Map<String, dynamic> toJson() => {
        'tenant_id': tenantId,
        'name': name,
        'class_id': classId,
        'exam_date': examDate,
        'total_marks': totalMarks,
        'status': status.value,
      };
}
