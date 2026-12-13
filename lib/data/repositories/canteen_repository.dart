/// کینٹین ریپوزیٹری
/// Canteen repository (Phase 15d, migration 078). Items are direct
/// Supabase writes; recording a sale is the atomic
/// canteen_record_sale RPC (stock decrement + sale row in one
/// transaction — overselling is structurally impossible).
/// Editing/selling requires connectivity, stated in the UI.
library;

import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../../core/services/supabase_service.dart';
import '../../core/utils/network_timeout.dart';
import '../../core/utils/paged_query.dart';
import '../models/canteen.dart';
import '../models/masjid.dart' show masjidDateStr;

abstract class ICanteenRepository {
  Future<List<CanteenItem>> listItems({required String tenantId});
  Future<CanteenItem> saveItem(CanteenItem item);
  Future<void> deleteItem({required String tenantId, required String itemId});

  /// Record a sale via RPC; returns the charged amount (rupees).
  Future<double> recordSale({
    required String tenantId,
    required String itemId,
    required int qty,
    String? studentId,
    String? idempotencyKey,
  });

  Future<List<CanteenSale>> salesForDate({
    required String tenantId,
    required DateTime date,
  });
}

class CanteenRepository implements ICanteenRepository {
  CanteenRepository({SupabaseClient? client}) : _clientOverride = client;

  final SupabaseClient? _clientOverride;
  SupabaseClient get _client => _clientOverride ?? SupabaseService.client;

  @override
  Future<List<CanteenItem>> listItems({required String tenantId}) async {
    return fetchAllPages(
      (from, to) => _client
          .from('canteen_items')
          .select()
          .eq('tenant_id', tenantId)
          .eq('is_active', true)
          .order('name')
          .order('id')
          .range(from, to),
      CanteenItem.fromJson,
    );
  }

  @override
  Future<CanteenItem> saveItem(CanteenItem item) async {
    final payload = item.toInsertJson();
    final row = item.id.isEmpty
        ? await _client
            .from('canteen_items')
            .insert(payload)
            .select()
            .single()
            .withNetworkTimeout()
        : await _client
            .from('canteen_items')
            .update(payload)
            .eq('id', item.id)
            .eq('tenant_id', item.tenantId)
            .select()
            .single()
            .withNetworkTimeout();
    return CanteenItem.fromJson(row);
  }

  @override
  Future<void> deleteItem(
      {required String tenantId, required String itemId}) async {
    // Soft-delete: sales history keeps its item reference.
    await _client
        .from('canteen_items')
        .update({'is_active': false})
        .eq('id', itemId)
        .eq('tenant_id', tenantId)
        .withNetworkTimeout();
  }

  @override
  Future<double> recordSale({
    required String tenantId,
    required String itemId,
    required int qty,
    String? studentId,
    String? idempotencyKey,
  }) async {
    // SEC-M13: stable key per sale attempt; a timeout retry replays
    // the same key so the server dedupes instead of double-selling.
    final key = idempotencyKey ?? const Uuid().v4();
    Future<dynamic> call() => _client.rpc('canteen_record_sale', params: {
          'p_tenant_id': tenantId,
          'p_item_id': itemId,
          'p_qty': qty,
          'p_student_id': studentId,
          'p_idempotency_key': key,
        }).withNetworkTimeout();
    dynamic res;
    try {
      res = await call();
    } on TimeoutException {
      res = await call();
    }
    final map = Map<String, dynamic>.from(res as Map);
    return (map['amount'] as num?)?.toDouble() ?? 0;
  }

  @override
  Future<List<CanteenSale>> salesForDate({
    required String tenantId,
    required DateTime date,
  }) async {
    return fetchAllPages(
      (from, to) => _client
          .from('canteen_sales')
          .select('*, canteen_items(name), students(name)')
          .eq('tenant_id', tenantId)
          .eq('sold_on', masjidDateStr(date))
          .order('created_at', ascending: false)
          .order('id')
          .range(from, to),
      CanteenSale.fromJson,
    );
  }
}

/// Map structural server errors to clear Urdu (pure, unit-tested).
String canteenErrorUrdu(Object error) {
  final s = error.toString();
  if (s.contains('stock insufficient') || s.contains('item unavailable')) {
    return 'اسٹاک کافی نہیں ہے — پہلے اسٹاک بڑھائیں';
  }
  if (s.contains('missing canteen.manage')) {
    return 'کینٹین کے انتظام کی اجازت نہیں ہے';
  }
  if (s.contains('23503') || s.contains('foreign key')) {
    return 'یہ ریکارڈ کسی اور جگہ استعمال ہو رہا ہے، حذف نہیں ہو سکتا';
  }
  return 'محفوظ نہیں ہو سکا — انٹرنیٹ چیک کر کے دوبارہ کوشش کریں';
}
