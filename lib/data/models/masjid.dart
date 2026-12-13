/// مسجد ماڈل
/// Masjid models (Phase 15d, migration 078): prayer times, duty
/// roster, khutbah schedule. Times are the madrasa's own — never
/// seeded or invented; unset prayers render honestly empty.
library;

/// The five daily prayers + Jumuah, in display order.
enum Prayer { fajr, dhuhr, asr, maghrib, isha, jumuah }

extension PrayerX on Prayer {
  String get dbValue => name;
  String get labelUr => switch (this) {
        Prayer.fajr => 'فجر',
        Prayer.dhuhr => 'ظہر',
        Prayer.asr => 'عصر',
        Prayer.maghrib => 'مغرب',
        Prayer.isha => 'عشاء',
        Prayer.jumuah => 'جمعہ',
      };
  static Prayer? fromDb(String? v) =>
      Prayer.values.where((p) => p.name == v).firstOrNull;
}

/// نماز کا وقت — adhan + jamaat time for one prayer.
class PrayerTime {
  final String tenantId;
  final Prayer prayer;

  /// 'HH:MM' 24h, null = not set.
  final String? adhanTime;
  final String? jamaatTime;
  final String? note;

  const PrayerTime({
    required this.tenantId,
    required this.prayer,
    this.adhanTime,
    this.jamaatTime,
    this.note,
  });

  factory PrayerTime.fromJson(Map<String, dynamic> j) => PrayerTime(
        tenantId: j['tenant_id'] as String? ?? '',
        prayer: PrayerX.fromDb(j['prayer'] as String?) ?? Prayer.fajr,
        adhanTime: _hhmm(j['adhan_time'] as String?),
        jamaatTime: _hhmm(j['jamaat_time'] as String?),
        note: j['note'] as String?,
      );

  Map<String, dynamic> toUpsertJson() => {
        'tenant_id': tenantId,
        'prayer': prayer.dbValue,
        'adhan_time': adhanTime,
        'jamaat_time': jamaatTime,
        'note': (note == null || note!.trim().isEmpty) ? null : note!.trim(),
      };

  bool get isSet => adhanTime != null || jamaatTime != null;
}

String? _hhmm(String? v) {
  if (v == null || v.length < 5) return null;
  return v.substring(0, 5);
}

/// 'HH:MM' 24h → 12h display with Urdu period marker (pure).
/// '05:30' → '5:30 صبح', '13:15' → '1:15 دوپہر', '19:45' → '7:45 شام'.
String prayerTimeLabel(String? hhmm) {
  if (hhmm == null) return '—';
  final parts = hhmm.split(':');
  if (parts.length != 2) return hhmm;
  final h = int.tryParse(parts[0]);
  final m = int.tryParse(parts[1]);
  if (h == null || m == null) return hhmm;
  final period = h < 12 ? 'صبح' : (h < 17 ? 'دوپہر' : 'شام');
  final h12 = h % 12 == 0 ? 12 : h % 12;
  return '$h12:${m.toString().padLeft(2, '0')} $period';
}

/// Next jamaat from [now] among set times (pure, unit-tested).
/// Returns the prayer + minutes until jamaat, or null when no
/// jamaat time is set / all of today's have passed.
({Prayer prayer, int minutesUntil})? nextJamaat(
    List<PrayerTime> times, DateTime now) {
  ({Prayer prayer, int minutesUntil})? best;
  for (final t in times) {
    if (t.prayer == Prayer.jumuah) continue;
    final jt = t.jamaatTime;
    if (jt == null) continue;
    final parts = jt.split(':');
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts.length > 1 ? parts[1] : '');
    if (h == null || m == null) continue;
    final at = DateTime(now.year, now.month, now.day, h, m);
    final diff = at.difference(now).inMinutes;
    if (diff < 0) continue;
    if (best == null || diff < best.minutesUntil) {
      best = (prayer: t.prayer, minutesUntil: diff);
    }
  }
  return best;
}

/// ڈیوٹی — imam/muezzin/khadim duty for a date.
enum DutyRole { imam, muezzin, khadim }

extension DutyRoleX on DutyRole {
  String get dbValue => name;
  String get labelUr => switch (this) {
        DutyRole.imam => 'امام',
        DutyRole.muezzin => 'مؤذن',
        DutyRole.khadim => 'خادم',
      };
  static DutyRole fromDb(String? v) =>
      DutyRole.values.where((r) => r.name == v).firstOrNull ?? DutyRole.imam;
}

class MasjidDuty {
  final String id;
  final String tenantId;
  final DateTime dutyDate;
  final DutyRole role;
  final String personName;
  final Prayer? prayer;
  final String? notes;

  const MasjidDuty({
    required this.id,
    required this.tenantId,
    required this.dutyDate,
    required this.role,
    required this.personName,
    this.prayer,
    this.notes,
  });

  factory MasjidDuty.fromJson(Map<String, dynamic> j) => MasjidDuty(
        id: j['id'] as String,
        tenantId: j['tenant_id'] as String? ?? '',
        dutyDate: DateTime.tryParse(j['duty_date'] as String? ?? '') ??
            DateTime.now(),
        role: DutyRoleX.fromDb(j['role'] as String?),
        personName: j['person_name'] as String? ?? '',
        prayer: PrayerX.fromDb(j['prayer'] as String?),
        notes: j['notes'] as String?,
      );

  Map<String, dynamic> toInsertJson() => {
        if (id.isNotEmpty) 'id': id,
        'tenant_id': tenantId,
        'duty_date': masjidDateStr(dutyDate),
        'role': role.dbValue,
        'person_name': personName,
        'prayer': prayer?.dbValue,
        'notes':
            (notes == null || notes!.trim().isEmpty) ? null : notes!.trim(),
      };
}

/// خطبہ — Friday khutbah schedule entry.
class KhutbahEntry {
  final String id;
  final String tenantId;
  final DateTime date;
  final String khateeb;
  final String? topic;

  const KhutbahEntry({
    required this.id,
    required this.tenantId,
    required this.date,
    required this.khateeb,
    this.topic,
  });

  factory KhutbahEntry.fromJson(Map<String, dynamic> j) => KhutbahEntry(
        id: j['id'] as String,
        tenantId: j['tenant_id'] as String? ?? '',
        date: DateTime.tryParse(j['khutbah_date'] as String? ?? '') ??
            DateTime.now(),
        khateeb: j['khateeb'] as String? ?? '',
        topic: j['topic'] as String?,
      );

  Map<String, dynamic> toInsertJson() => {
        if (id.isNotEmpty) 'id': id,
        'tenant_id': tenantId,
        'khutbah_date': masjidDateStr(date),
        'khateeb': khateeb,
        'topic':
            (topic == null || topic!.trim().isEmpty) ? null : topic!.trim(),
      };
}

String masjidDateStr(DateTime d) => '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';
