/// تعلیمی کیلنڈر — ریپوزیٹری
/// Academic-calendar repository (Phase 13c, migration 068): attendance
/// timings, holidays, weekly-off/session settings.
///
/// READ PATH — Drift cache first (`academic_calendar_cache`) with a
/// background remote refresh, then remote, then a synthetic
/// single-default-register fallback. Attendance marking must never break because the calendar
/// could not load: offline with a cache keeps the real timings;
/// offline without one keeps the legacy «روزانہ» register (the server
/// fill trigger assigns the real default timing on sync). The UI is
/// told honestly which source served the calendar
/// ([AcademicCalendar.fromCache] / [AcademicCalendar.isFallback]).
///
/// WRITE PATH — direct Supabase writes (daily-records pattern), RLS
/// gated on calendar.manage server-side; management therefore needs
/// connectivity and failures throw the real error. Every successful
/// write refreshes the local cache via a reload.
///
/// Tenant identity/authority comes from the trusted auth context in
/// RLS (is_tenant_member + tenant_has_permission); tenant_id in
/// payloads/queries is scoping, not authority.
library;

import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/services/supabase_service.dart';
import '../../core/utils/network_timeout.dart';
import '../../core/utils/paged_query.dart';
import '../local/app_database.dart' hide SyncQueue;
import '../models/academic_calendar.dart';

abstract class IAcademicCalendarRepository {
  /// Load the tenant calendar (remote → cache → fallback).
  Future<AcademicCalendar> loadCalendar({required String tenantId});

  /// Create a timing; returns the stored row.
  Future<AttendanceTiming> createTiming(AttendanceTiming timing);

  /// Update name/order/active of an existing timing.
  Future<void> updateTiming(AttendanceTiming timing);

  /// Persist a new display order (sort_order = index).
  Future<void> reorderTimings({
    required String tenantId,
    required List<String> orderedTimingIds,
  });

  /// Hard-delete a timing. The UI only offers this for deactivated
  /// timings; the server FK (RESTRICT) refuses if records exist.
  Future<void> deleteTiming({required String tenantId, required String id});

  /// Add/replace the special-date entry for its date (unique per
  /// tenant+date, so re-adding a date edits it).
  Future<AcademicHoliday> upsertHoliday(AcademicHoliday holiday);

  Future<void> deleteHoliday({required String tenantId, required String id});

  /// Save weekly-off days + session fields.
  Future<void> saveSettings(TenantCalendarSettings settings);

  /// All tenant classes with darja names + active student counts
  /// (who-didn't-mark grid rows).
  Future<List<CalendarClassRef>> listClasses({required String tenantId});

  /// Display names for marker user ids (profiles, RLS-gated,
  /// best-effort: missing ids simply stay unnamed).
  Future<Map<String, String>> markerNames(List<String> userIds);
}

class AcademicCalendarRepository implements IAcademicCalendarRepository {
  AcademicCalendarRepository(this._db, {SupabaseClient? client})
      : _injectedClient = client;

  final AppDatabase _db;
  final SupabaseClient? _injectedClient;

  /// Lazy: constructing the repository must not throw before
  /// Supabase is initialised (tests, early shell) — loadCalendar's
  /// cache/fallback path handles that honestly.
  SupabaseClient get _client => _injectedClient ?? SupabaseService.client;

  @override
  Future<AcademicCalendar> loadCalendar({required String tenantId}) async {
    // Cache first: attendance marking must never wait on the network
    // when this device already knows the calendar. The remote refresh
    // runs in the background and updates the cache for the next open;
    // pull-to-refresh / management writes reload explicitly.
    final cached = await _readCache(tenantId);
    if (cached != null) {
      unawaited(_refreshCache(tenantId));
      return cached;
    }
    try {
      final calendar = await _loadRemote(tenantId);
      await _writeCache(calendar);
      return calendar;
    } catch (_) {
      return AcademicCalendar.fallback(tenantId);
    }
  }

  Future<void> _refreshCache(String tenantId) async {
    try {
      final calendar = await _loadRemote(tenantId);
      if (!calendar.isFallback) await _writeCache(calendar);
    } catch (_) {
      // Offline refresh failure keeps the existing cache.
    }
  }

  Future<AcademicCalendar> _loadRemote(String tenantId) async {
    // Parallel + short timeout: attendance marking waits on this, so
    // an offline device must reach the cache/fallback in seconds,
    // not after three sequential 20s stalls.
    const limit = Duration(seconds: 3);
    final results = await Future.wait<dynamic>([
      _client
          .from('attendance_timings')
          .select()
          .eq('tenant_id', tenantId)
          .order('sort_order')
          .withNetworkTimeout(limit),
      _client
          .from('academic_holidays')
          .select()
          .eq('tenant_id', tenantId)
          .order('holiday_date')
          .withNetworkTimeout(limit),
      _client
          .from('tenant_calendar_settings')
          .select()
          .eq('tenant_id', tenantId)
          .maybeSingle()
          .withNetworkTimeout(limit),
    ]);
    final timingRows = results[0];
    final holidayRows = results[1];
    final settingsRow = results[2] as Map<String, dynamic>?;
    final timings = (timingRows as List)
        .map((r) => AttendanceTiming.fromJson(r as Map<String, dynamic>))
        .toList();
    if (timings.isEmpty) {
      // Pre-068 server / unprovisioned tenant: behave as legacy.
      return AcademicCalendar.fallback(tenantId);
    }
    return AcademicCalendar(
      tenantId: tenantId,
      timings: timings,
      holidays: (holidayRows as List)
          .map((r) => AcademicHoliday.fromJson(r as Map<String, dynamic>))
          .toList(),
      settings: settingsRow == null
          ? TenantCalendarSettings(tenantId: tenantId)
          : TenantCalendarSettings.fromJson(settingsRow),
    );
  }

  Future<void> _writeCache(AcademicCalendar calendar) async {
    try {
      await _db.customStatement(
        'INSERT INTO academic_calendar_cache (tenant_id, payload, cached_at) '
        'VALUES (?, ?, ?) '
        'ON CONFLICT(tenant_id) DO UPDATE SET payload = excluded.payload, '
        'cached_at = excluded.cached_at',
        [
          calendar.tenantId,
          jsonEncode(calendar.toCacheJson()),
          DateTime.now().millisecondsSinceEpoch,
        ],
      );
    } catch (_) {
      // Cache is best-effort; a failed write must not fail the load.
    }
  }

  Future<AcademicCalendar?> _readCache(String tenantId) async {
    try {
      final rows = await _db.customSelect(
        'SELECT payload FROM academic_calendar_cache WHERE tenant_id = ?',
        variables: [Variable.withString(tenantId)],
      ).get();
      if (rows.isEmpty) return null;
      final payload = rows.first.data['payload'] as String?;
      if (payload == null) return null;
      final decoded = jsonDecode(payload);
      if (decoded is! Map) return null;
      final calendar =
          AcademicCalendar.fromCacheJson(Map<String, dynamic>.from(decoded));
      return calendar.timings.isEmpty ? null : calendar;
    } catch (_) {
      return null;
    }
  }

  /// Reload + recache after a write; returns the fresh calendar.
  Future<AcademicCalendar> _refresh(String tenantId) async {
    final calendar = await _loadRemote(tenantId);
    await _writeCache(calendar);
    return calendar;
  }

  @override
  Future<AttendanceTiming> createTiming(AttendanceTiming timing) async {
    final row = await _client
        .from('attendance_timings')
        .insert({
          'tenant_id': timing.tenantId,
          'name_urdu': timing.nameUrdu.trim(),
          'name_en': timing.nameEn,
          'sort_order': timing.sortOrder,
          'is_active': timing.isActive,
          'is_default': false,
        })
        .select()
        .single()
        .withNetworkTimeout();
    await _refresh(timing.tenantId);
    return AttendanceTiming.fromJson(row);
  }

  @override
  Future<void> updateTiming(AttendanceTiming timing) async {
    await _client
        .from('attendance_timings')
        .update({
          'name_urdu': timing.nameUrdu.trim(),
          'name_en': timing.nameEn,
          'sort_order': timing.sortOrder,
          'is_active': timing.isActive,
        })
        .eq('id', timing.id!)
        .eq('tenant_id', timing.tenantId)
        .withNetworkTimeout();
    await _refresh(timing.tenantId);
  }

  @override
  Future<void> reorderTimings({
    required String tenantId,
    required List<String> orderedTimingIds,
  }) async {
    for (var i = 0; i < orderedTimingIds.length; i++) {
      await _client
          .from('attendance_timings')
          .update({'sort_order': i})
          .eq('id', orderedTimingIds[i])
          .eq('tenant_id', tenantId)
          .withNetworkTimeout();
    }
    await _refresh(tenantId);
  }

  @override
  Future<void> deleteTiming({
    required String tenantId,
    required String id,
  }) async {
    await _client
        .from('attendance_timings')
        .delete()
        .eq('id', id)
        .eq('tenant_id', tenantId)
        .withNetworkTimeout();
    await _refresh(tenantId);
  }

  @override
  Future<AcademicHoliday> upsertHoliday(AcademicHoliday holiday) async {
    final row = await _client
        .from('academic_holidays')
        .upsert(
          {
            'tenant_id': holiday.tenantId,
            'holiday_date': calendarDateKey(holiday.date),
            'title_urdu': holiday.titleUrdu.trim(),
            'kind': holiday.kind.code,
          },
          onConflict: 'tenant_id,holiday_date',
        )
        .select()
        .single()
        .withNetworkTimeout();
    await _refresh(holiday.tenantId);
    return AcademicHoliday.fromJson(row);
  }

  @override
  Future<void> deleteHoliday({
    required String tenantId,
    required String id,
  }) async {
    await _client
        .from('academic_holidays')
        .delete()
        .eq('id', id)
        .eq('tenant_id', tenantId)
        .withNetworkTimeout();
    await _refresh(tenantId);
  }

  @override
  Future<void> saveSettings(TenantCalendarSettings settings) async {
    await _client
        .from('tenant_calendar_settings')
        .upsert(settings.toJson(), onConflict: 'tenant_id')
        .withNetworkTimeout();
    await _refresh(settings.tenantId);
  }

  @override
  Future<List<CalendarClassRef>> listClasses({
    required String tenantId,
  }) async {
    final classRows = await fetchAllPages(
      (from, to) => _client
          .from('classes')
          .select('id, name, darjas!classes_darja_id_fkey(name)')
          .eq('tenant_id', tenantId)
          .order('name')
          .order('id')
          .range(from, to),
      (r) => r,
    );
    // Active student counts per class: exact head-counts in
    // parallel (PERF-C3 — the old read downloaded every student's
    // class_id and silently capped at 1,000, under-counting).
    final counts = <String, int>{};
    try {
      final perClass = await Future.wait([
        for (final r in classRows)
          exactCount(_client
              .from('students')
              .select('id')
              .eq('tenant_id', tenantId)
              .eq('class_id', r['id'] as String)
              .eq('is_active', true)
              .isFilter('deleted_at', null)),
      ]);
      for (var i = 0; i < classRows.length; i++) {
        counts[classRows[i]['id'] as String] = perClass[i];
      }
    } catch (_) {
      // Counts are display-only; the grid works without them.
    }
    return [
      for (final r in classRows)
        CalendarClassRef(
          id: r['id'] as String,
          name: r['name'] as String? ?? '',
          darjaName: (r['darjas'] as Map<String, dynamic>?)?['name'] as String?,
          studentCount: counts[r['id']] ?? 0,
        ),
    ];
  }

  @override
  Future<Map<String, String>> markerNames(List<String> userIds) async {
    final ids = userIds.where((id) => id.isNotEmpty).toSet().toList();
    if (ids.isEmpty) return const {};
    try {
      final rows = await fetchAllPages(
        (from, to) => _client
            .from('profiles')
            .select('id, name')
            .inFilter('id', ids)
            .order('id')
            .range(from, to),
        (r) => r,
      );
      return {
        for (final r in rows)
          if (r['name'] is String && (r['name'] as String).trim().isNotEmpty)
            r['id'] as String: (r['name'] as String).trim(),
      };
    } catch (_) {
      return const {};
    }
  }
}
