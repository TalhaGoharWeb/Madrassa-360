/// گھر کا کام — ماڈلز
/// Homework models (Phase 14f, migration 073). Row shapes mirror
/// the migration exactly; [HomeworkStatus.dbValue]s are the
/// CHECK-constraint strings, stored verbatim. A student with no
/// completion row is simply not marked yet — there is no third
/// stored state.
library;

import '../../core/utils/json_parse.dart';

/// تکمیل کی حالت — whether one student did the assignment.
enum HomeworkStatus {
  done('done', 'کر لیا'),
  notDone('not_done', 'نہیں کیا');

  const HomeworkStatus(this.dbValue, this.labelUr);

  final String dbValue;
  final String labelUr;

  static HomeworkStatus? fromDb(String? v) {
    for (final s in HomeworkStatus.values) {
      if (s.dbValue == v) return s;
    }
    return null;
  }
}

String homeworkDateStr(DateTime d) => d.toIso8601String().substring(0, 10);

/// One class assignment.
class Homework {
  final String id;
  final String tenantId;
  final String classId;
  final String subject;
  final String title;
  final String? description;

  /// yyyy-MM-dd.
  final String assignedOn;

  /// yyyy-MM-dd, never before [assignedOn] (DB CHECK).
  final String dueOn;
  final String? createdBy;

  const Homework({
    required this.id,
    required this.tenantId,
    required this.classId,
    required this.subject,
    required this.title,
    this.description,
    required this.assignedOn,
    required this.dueOn,
    this.createdBy,
  });

  factory Homework.fromJson(Map<String, dynamic> j) => Homework(
        id: jsonString(j['id']),
        tenantId: jsonString(j['tenant_id']),
        classId: jsonString(j['class_id']),
        subject: jsonString(j['subject']),
        title: jsonString(j['title']),
        description: jsonStringOrNull(j['description']),
        assignedOn: jsonString(j['assigned_on']),
        dueOn: jsonString(j['due_on']),
        createdBy: jsonStringOrNull(j['created_by']),
      );

  /// Insert payload (id/created_by stamped by the repository).
  Map<String, dynamic> toInsertJson() => {
        'tenant_id': tenantId,
        'class_id': classId,
        'subject': subject,
        'title': title,
        'description': description,
        'assigned_on': assignedOn,
        'due_on': dueOn,
        if (createdBy != null) 'created_by': createdBy,
      };

  /// True when [today] (yyyy-MM-dd) is past the due date.
  bool isOverdue(String today) => dueOn.compareTo(today) < 0;

  /// True when due today or tomorrow relative to [today].
  bool isDueSoon(String today, String tomorrow) =>
      dueOn == today || dueOn == tomorrow;
}

/// One student's marking for one assignment.
class HomeworkCompletion {
  final String tenantId;
  final String homeworkId;
  final String studentId;
  final HomeworkStatus status;
  final String? markedBy;

  const HomeworkCompletion({
    required this.tenantId,
    required this.homeworkId,
    required this.studentId,
    required this.status,
    this.markedBy,
  });

  factory HomeworkCompletion.fromJson(Map<String, dynamic> j) =>
      HomeworkCompletion(
        tenantId: jsonString(j['tenant_id']),
        homeworkId: jsonString(j['homework_id']),
        studentId: jsonString(j['student_id']),
        status: HomeworkStatus.fromDb(jsonStringOrNull(j['status'])) ??
            HomeworkStatus.notDone,
        markedBy: jsonStringOrNull(j['marked_by']),
      );

  Map<String, dynamic> toUpsertJson() => {
        'tenant_id': tenantId,
        'homework_id': homeworkId,
        'student_id': studentId,
        'status': status.dbValue,
        if (markedBy != null) 'marked_by': markedBy,
      };

  HomeworkCompletion copyWith({HomeworkStatus? status}) => HomeworkCompletion(
        tenantId: tenantId,
        homeworkId: homeworkId,
        studentId: studentId,
        status: status ?? this.status,
        markedBy: markedBy,
      );
}

/// Completion tally for one assignment against the class roster.
/// [unmarked] students have no row yet — they are NOT silently
/// counted as not-done in the tally (the WhatsApp reminder list is
/// the one place unmarked joins not-done, and it says so).
class HomeworkTally {
  final int done;
  final int notDone;
  final int unmarked;

  const HomeworkTally({
    required this.done,
    required this.notDone,
    required this.unmarked,
  });

  int get total => done + notDone + unmarked;

  /// «3 از 4» style count for list rows.
  String get doneLabel => '$done از $total';
}

/// Tally [completions] (keyed by student id) against [rosterIds].
/// Completions for students no longer on the roster are ignored —
/// the roster is the denominator the ustaz sees.
HomeworkTally tallyHomework(
  List<String> rosterIds,
  Map<String, HomeworkCompletion> completions,
) {
  var done = 0;
  var notDone = 0;
  var unmarked = 0;
  for (final id in rosterIds) {
    switch (completions[id]?.status) {
      case HomeworkStatus.done:
        done++;
      case HomeworkStatus.notDone:
        notDone++;
      case null:
        unmarked++;
    }
  }
  return HomeworkTally(done: done, notDone: notDone, unmarked: unmarked);
}

/// Subject presets for the assign form (free text stays possible —
/// madrasa subjects vary by darja).
const List<String> homeworkSubjectPresets = [
  'قرآن',
  'حدیث',
  'فقہ',
  'عربی',
  'اردو',
  'ریاضی',
  'انگریزی',
];
