/// حفظ، نماز اور تربیت کے روزانہ ریکارڈ — ماڈلز
/// Daily-record models (Phase 13a): Hifz/Nazira/Qaidah, Namaz tracker,
/// Tarbiyat chart. Row shapes mirror migration 067 exactly; enum
/// `dbValue`s are the CHECK-constraint strings, stored verbatim.
library;

/// شعبہ — which Quran track a hifz record belongs to.
enum HifzTrack {
  hifz('hifz', 'حفظ'),
  nazira('nazira', 'ناظرہ'),
  qaidah('qaidah', 'قاعدہ');

  const HifzTrack(this.dbValue, this.labelUr);

  final String dbValue;
  final String labelUr;

  static HifzTrack fromDb(String? v) => HifzTrack.values.firstWhere(
        (t) => t.dbValue == v,
        orElse: () => HifzTrack.hifz,
      );
}

/// درجہ — quality grade for sabaq/sabqi/manzil.
enum HifzGrade {
  excellent('excellent', 'ممتاز'),
  good('good', 'اچھا'),
  fair('fair', 'مناسب'),
  weak('weak', 'کمزور');

  const HifzGrade(this.dbValue, this.labelUr);

  final String dbValue;
  final String labelUr;

  static HifzGrade? fromDb(String? v) {
    for (final g in HifzGrade.values) {
      if (g.dbValue == v) return g;
    }
    return null;
  }
}

/// نماز کی حالت — where/whether one prayer was offered.
enum NamazStatus {
  masjid('masjid', 'مسجد'),
  home('home', 'گھر'),
  qada('qada', 'قضا'),
  missed('missed', 'چھوٹی');

  const NamazStatus(this.dbValue, this.labelUr);

  final String dbValue;
  final String labelUr;

  static NamazStatus? fromDb(String? v) {
    for (final s in NamazStatus.values) {
      if (s.dbValue == v) return s;
    }
    return null;
  }
}

/// The five daily prayers, in order, with their column names.
enum Prayer {
  fajr('fajr', 'فجر'),
  dhuhr('dhuhr', 'ظہر'),
  asr('asr', 'عصر'),
  maghrib('maghrib', 'مغرب'),
  isha('isha', 'عشاء');

  const Prayer(this.column, this.labelUr);

  final String column;
  final String labelUr;
}

String _dateStr(DateTime d) => d.toIso8601String().substring(0, 10);

int? _intOrNull(Object? v) => (v as num?)?.toInt();

/// جماعت — a class row for the record screens' picker.
class RecordClass {
  final String id;
  final String name;
  final String? darjaName;

  const RecordClass({required this.id, required this.name, this.darjaName});

  factory RecordClass.fromJson(Map<String, dynamic> j) {
    final darja = j['darjas'];
    return RecordClass(
      id: j['id'] as String,
      name: (j['name'] ?? '') as String,
      darjaName: darja is Map ? darja['name'] as String? : null,
    );
  }
}

/// طالب علم — one roster row on the record screens.
class RecordStudent {
  final String id;
  final String name;
  final String rollNo;
  final String classId;

  const RecordStudent({
    required this.id,
    required this.name,
    required this.rollNo,
    required this.classId,
  });

  factory RecordStudent.fromJson(Map<String, dynamic> j) => RecordStudent(
        id: j['id'] as String,
        name: (j['name'] ?? '') as String,
        rollNo: (j['roll_no'] ?? '') as String,
        classId: (j['class_id'] ?? '') as String,
      );
}

/// حفظ کا روزانہ ریکارڈ — one student's sabaq/sabqi/manzil for a day.
class HifzDailyRecord {
  final String? id;
  final String tenantId;
  final String studentId;
  final String recordDate; // yyyy-MM-dd
  final HifzTrack track;
  final int? sabaqPara;
  final int? sabaqSurah;
  final int? sabaqFromAyah;
  final int? sabaqToAyah;
  final int? sabaqMistakes;
  final HifzGrade? sabaqGrade;
  final int? sabqiPara;
  final int? sabqiMistakes;
  final HifzGrade? sabqiGrade;
  final int? manzilPara;
  final int? manzilMistakes;
  final HifzGrade? manzilGrade;
  final String? listenerName;
  final String? notes;
  final String? recordedBy;

  const HifzDailyRecord({
    this.id,
    required this.tenantId,
    required this.studentId,
    required this.recordDate,
    this.track = HifzTrack.hifz,
    this.sabaqPara,
    this.sabaqSurah,
    this.sabaqFromAyah,
    this.sabaqToAyah,
    this.sabaqMistakes,
    this.sabaqGrade,
    this.sabqiPara,
    this.sabqiMistakes,
    this.sabqiGrade,
    this.manzilPara,
    this.manzilMistakes,
    this.manzilGrade,
    this.listenerName,
    this.notes,
    this.recordedBy,
  });

  factory HifzDailyRecord.fromJson(Map<String, dynamic> j) => HifzDailyRecord(
        id: j['id'] as String?,
        tenantId: (j['tenant_id'] ?? '') as String,
        studentId: (j['student_id'] ?? '') as String,
        recordDate: (j['record_date'] ?? '') as String,
        track: HifzTrack.fromDb(j['track'] as String?),
        sabaqPara: _intOrNull(j['sabaq_para']),
        sabaqSurah: _intOrNull(j['sabaq_surah']),
        sabaqFromAyah: _intOrNull(j['sabaq_from_ayah']),
        sabaqToAyah: _intOrNull(j['sabaq_to_ayah']),
        sabaqMistakes: _intOrNull(j['sabaq_mistakes']),
        sabaqGrade: HifzGrade.fromDb(j['sabaq_grade'] as String?),
        sabqiPara: _intOrNull(j['sabqi_para']),
        sabqiMistakes: _intOrNull(j['sabqi_mistakes']),
        sabqiGrade: HifzGrade.fromDb(j['sabqi_grade'] as String?),
        manzilPara: _intOrNull(j['manzil_para']),
        manzilMistakes: _intOrNull(j['manzil_mistakes']),
        manzilGrade: HifzGrade.fromDb(j['manzil_grade'] as String?),
        listenerName: j['listener_name'] as String?,
        notes: j['notes'] as String?,
        recordedBy: j['recorded_by'] as String?,
      );

  /// Upsert payload. The conflict target is the table's
  /// UNIQUE(tenant_id, student_id, record_date) — one record per
  /// student per day, so a retry overwrites rather than duplicates.
  Map<String, dynamic> toUpsertJson() => {
        'tenant_id': tenantId,
        'student_id': studentId,
        'record_date': recordDate,
        'track': track.dbValue,
        'sabaq_para': sabaqPara,
        'sabaq_surah': sabaqSurah,
        'sabaq_from_ayah': sabaqFromAyah,
        'sabaq_to_ayah': sabaqToAyah,
        'sabaq_mistakes': sabaqMistakes,
        'sabaq_grade': sabaqGrade?.dbValue,
        'sabqi_para': sabqiPara,
        'sabqi_mistakes': sabqiMistakes,
        'sabqi_grade': sabqiGrade?.dbValue,
        'manzil_para': manzilPara,
        'manzil_mistakes': manzilMistakes,
        'manzil_grade': manzilGrade?.dbValue,
        'listener_name': listenerName,
        'notes': notes,
        'recorded_by': recordedBy,
      };
}

/// حفظ کی پیش رفت — 30-para tracker state for one student.
class StudentHifzProgress {
  final String tenantId;
  final String studentId;
  final HifzTrack track;
  final int? currentPara;
  final int completedParas;
  final DateTime? startedOn;
  final DateTime? targetDate;

  const StudentHifzProgress({
    required this.tenantId,
    required this.studentId,
    this.track = HifzTrack.hifz,
    this.currentPara,
    this.completedParas = 0,
    this.startedOn,
    this.targetDate,
  });

  factory StudentHifzProgress.fromJson(Map<String, dynamic> j) =>
      StudentHifzProgress(
        tenantId: (j['tenant_id'] ?? '') as String,
        studentId: (j['student_id'] ?? '') as String,
        track: HifzTrack.fromDb(j['track'] as String?),
        currentPara: _intOrNull(j['current_para']),
        completedParas: _intOrNull(j['completed_paras']) ?? 0,
        startedOn: DateTime.tryParse((j['started_on'] ?? '') as String),
        targetDate: DateTime.tryParse((j['target_date'] ?? '') as String),
      );

  Map<String, dynamic> toUpsertJson() => {
        'tenant_id': tenantId,
        'student_id': studentId,
        'track': track.dbValue,
        'current_para': currentPara,
        'completed_paras': completedParas,
        'started_on': startedOn == null ? null : _dateStr(startedOn!),
        'target_date': targetDate == null ? null : _dateStr(targetDate!),
      };

  /// Projected completion date from the pace so far, or null when the
  /// data cannot support an honest estimate (no start date, nothing
  /// completed yet, or already complete). Pace = completed paras over
  /// elapsed days since [startedOn]; remaining paras at that pace.
  DateTime? projectedCompletion({DateTime? today}) {
    final start = startedOn;
    if (start == null || completedParas <= 0 || completedParas >= 30) {
      return null;
    }
    final now = today ?? DateTime.now();
    final elapsedDays = now.difference(start).inDays;
    if (elapsedDays <= 0) return null;
    final daysPerPara = elapsedDays / completedParas;
    final remainingDays = ((30 - completedParas) * daysPerPara).ceil();
    return now.add(Duration(days: remainingDays));
  }
}

/// نماز کا روزانہ ریکارڈ — one student's five prayers for a day.
class NamazDailyRecord {
  final String? id;
  final String tenantId;
  final String studentId;
  final String recordDate; // yyyy-MM-dd
  final Map<Prayer, NamazStatus?> prayers;
  final bool? sunnahDone;
  final bool? nawafilDone;
  final String? notes;
  final String? recordedBy;

  const NamazDailyRecord({
    this.id,
    required this.tenantId,
    required this.studentId,
    required this.recordDate,
    this.prayers = const {},
    this.sunnahDone,
    this.nawafilDone,
    this.notes,
    this.recordedBy,
  });

  NamazStatus? statusOf(Prayer p) => prayers[p];

  /// How many of the five prayers carry any mark.
  int get markedCount => Prayer.values.where((p) => prayers[p] != null).length;

  factory NamazDailyRecord.fromJson(Map<String, dynamic> j) => NamazDailyRecord(
        id: j['id'] as String?,
        tenantId: (j['tenant_id'] ?? '') as String,
        studentId: (j['student_id'] ?? '') as String,
        recordDate: (j['record_date'] ?? '') as String,
        prayers: {
          for (final p in Prayer.values)
            p: NamazStatus.fromDb(j[p.column] as String?),
        },
        sunnahDone: j['sunnah_done'] as bool?,
        nawafilDone: j['nawafil_done'] as bool?,
        notes: j['notes'] as String?,
        recordedBy: j['recorded_by'] as String?,
      );

  Map<String, dynamic> toUpsertJson() => {
        'tenant_id': tenantId,
        'student_id': studentId,
        'record_date': recordDate,
        for (final p in Prayer.values) p.column: prayers[p]?.dbValue,
        'sunnah_done': sunnahDone,
        'nawafil_done': nawafilDone,
        'notes': notes,
        'recorded_by': recordedBy,
      };

  NamazDailyRecord copyWith({
    Map<Prayer, NamazStatus?>? prayers,
    bool? sunnahDone,
    bool? nawafilDone,
    String? notes,
    String? recordedBy,
  }) =>
      NamazDailyRecord(
        id: id,
        tenantId: tenantId,
        studentId: studentId,
        recordDate: recordDate,
        prayers: prayers ?? this.prayers,
        sunnahDone: sunnahDone ?? this.sunnahDone,
        nawafilDone: nawafilDone ?? this.nawafilDone,
        notes: notes ?? this.notes,
        recordedBy: recordedBy ?? this.recordedBy,
      );
}

/// تربیت کا روزانہ ریکارڈ — akhlaq/aadab/routine scores for a day.
class TarbiyatDailyRecord {
  final String? id;
  final String tenantId;
  final String studentId;
  final String recordDate; // yyyy-MM-dd
  final int? akhlaq;
  final int? aadab;
  final int? routine;
  final String? activities;
  final String? goal;
  final String? notes;
  final String? recordedBy;

  const TarbiyatDailyRecord({
    this.id,
    required this.tenantId,
    required this.studentId,
    required this.recordDate,
    this.akhlaq,
    this.aadab,
    this.routine,
    this.activities,
    this.goal,
    this.notes,
    this.recordedBy,
  });

  factory TarbiyatDailyRecord.fromJson(Map<String, dynamic> j) =>
      TarbiyatDailyRecord(
        id: j['id'] as String?,
        tenantId: (j['tenant_id'] ?? '') as String,
        studentId: (j['student_id'] ?? '') as String,
        recordDate: (j['record_date'] ?? '') as String,
        akhlaq: _intOrNull(j['akhlaq']),
        aadab: _intOrNull(j['aadab']),
        routine: _intOrNull(j['routine']),
        activities: j['activities'] as String?,
        goal: j['goal'] as String?,
        notes: j['notes'] as String?,
        recordedBy: j['recorded_by'] as String?,
      );

  Map<String, dynamic> toUpsertJson() => {
        'tenant_id': tenantId,
        'student_id': studentId,
        'record_date': recordDate,
        'akhlaq': akhlaq,
        'aadab': aadab,
        'routine': routine,
        'activities': activities,
        'goal': goal,
        'notes': notes,
        'recorded_by': recordedBy,
      };
}
