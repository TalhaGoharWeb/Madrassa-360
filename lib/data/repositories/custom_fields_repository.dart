/// اپنے خانے — ریپوزیٹری
/// Custom field definitions repository (phase 14g, migration 074).
///
/// Definitions are read member-wide and written by tenant admins
/// (RLS mirrors tenant_settings, 004). Reads are cache-first
/// best-effort (13c calendar spirit): the last fetched definitions
/// are kept in SharedPreferences per tenant+entity, so student /
/// staff forms still render their custom section offline; with no
/// cache and no network the form simply shows no custom section —
/// it never breaks. Writes go direct to Supabase and throw the
/// real error (never a fake success); managing definitions
/// therefore needs connectivity, stated in the settings UI.
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/services/supabase_service.dart';
import '../../core/utils/network_timeout.dart';
import '../../core/utils/paged_query.dart';
import '../models/custom_field.dart';

abstract class ICustomFieldsRepository {
  /// All definitions (active + deactivated) for one entity.
  /// Cache-first: remote refresh updates the cache; a failed
  /// refresh returns the cache, or empty when never fetched.
  Future<List<CustomFieldDefinition>> listDefinitions({
    required String tenantId,
    required CustomFieldEntity entity,
  });

  /// Insert or update one definition; returns the stored row.
  Future<CustomFieldDefinition> saveDefinition(
    CustomFieldDefinition definition,
  );

  /// Cache-only definitions (no network) — reports are local-only
  /// by hard rule; empty when never fetched on this device.
  Future<List<CustomFieldDefinition>> cachedDefinitions({
    required String tenantId,
    required CustomFieldEntity entity,
  });

  /// Deactivate (values retained) or reactivate one definition.
  Future<CustomFieldDefinition> setActive({
    required String id,
    required bool isActive,
  });
}

class CustomFieldsRepository implements ICustomFieldsRepository {
  /// [client] is a test seam (fee-repository pattern).
  CustomFieldsRepository({SupabaseClient? client}) : _clientOverride = client;

  final SupabaseClient? _clientOverride;

  SupabaseClient get _client => _clientOverride ?? SupabaseService.client;

  static String _cacheKey(String tenantId, CustomFieldEntity entity) =>
      'custom_fields_${tenantId}_${entity.key}';

  @override
  Future<List<CustomFieldDefinition>> listDefinitions({
    required String tenantId,
    required CustomFieldEntity entity,
  }) async {
    try {
      final definitions = await fetchAllPages(
        (from, to) => _client
            .from('custom_field_definitions')
            .select()
            .eq('tenant_id', tenantId)
            .eq('entity', entity.key)
            .order('sort_order')
            .order('id')
            .range(from, to),
        CustomFieldDefinition.fromJson,
      ).timeout(const Duration(seconds: 8));
      await _writeCache(tenantId, entity, definitions);
      return definitions;
    } catch (_) {
      // Offline / pre-074 server: cached definitions or none.
      // Forms must never break over custom fields.
      return _readCache(tenantId, entity);
    }
  }

  @override
  Future<List<CustomFieldDefinition>> cachedDefinitions({
    required String tenantId,
    required CustomFieldEntity entity,
  }) =>
      _readCache(tenantId, entity);

  @override
  Future<CustomFieldDefinition> saveDefinition(
    CustomFieldDefinition definition,
  ) async {
    final row = await _client
        .from('custom_field_definitions')
        .upsert(definition.toJson())
        .select()
        .single()
        .withNetworkTimeout();
    final saved = CustomFieldDefinition.fromJson(row);
    await _refreshCacheEntry(saved);
    return saved;
  }

  @override
  Future<CustomFieldDefinition> setActive({
    required String id,
    required bool isActive,
  }) async {
    final row = await _client
        .from('custom_field_definitions')
        .update({'is_active': isActive})
        .eq('id', id)
        .select()
        .single()
        .withNetworkTimeout();
    final saved = CustomFieldDefinition.fromJson(row);
    await _refreshCacheEntry(saved);
    return saved;
  }

  Future<List<CustomFieldDefinition>> _readCache(
    String tenantId,
    CustomFieldEntity entity,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_cacheKey(tenantId, entity));
      if (raw == null) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return [
        for (final r in decoded)
          if (r is Map<String, dynamic>) CustomFieldDefinition.fromJson(r),
      ];
    } catch (_) {
      return const [];
    }
  }

  Future<void> _writeCache(
    String tenantId,
    CustomFieldEntity entity,
    List<CustomFieldDefinition> definitions,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _cacheKey(tenantId, entity),
        jsonEncode([for (final d in definitions) d.toJson()]),
      );
    } catch (_) {
      // Cache is best-effort only.
    }
  }

  Future<void> _refreshCacheEntry(CustomFieldDefinition saved) async {
    final cached = await _readCache(saved.tenantId, saved.entity);
    final next = [
      for (final d in cached)
        if (d.id != saved.id) d,
      saved,
    ]..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
    await _writeCache(saved.tenantId, saved.entity, next);
  }
}
