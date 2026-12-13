/// نقل ریپوزیٹری
/// Transport repository (Phase 15d, migration 078).
///
/// The Phase-8 UnavailableTransportRepository contract is gone —
/// real tables now exist. WRITE PATH: direct Supabase writes,
/// RLS-enforced (067/076 pattern); managing requires connectivity,
/// stated in the UI. Monthly fee charging is the atomic
/// transport_charge_monthly_fee RPC (idempotent via
/// transport_fee_charges UNIQUE — re-running never double-charges).
library;

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/services/supabase_service.dart';
import '../../core/utils/network_timeout.dart';
import '../models/transport.dart';

abstract class ITransportRepository {
  Future<List<TransportRoute>> listRoutes({required String tenantId});
  Future<TransportRoute> saveRoute(TransportRoute route);
  Future<void> deleteRoute({required String tenantId, required String routeId});

  /// Active riders tenant-wide, with student names.
  Future<List<TransportStudent>> activeRiders({required String tenantId});

  /// One student's active route assignment (parent view), or null.
  Future<TransportStudent?> riderForStudent({
    required String tenantId,
    required String studentId,
  });

  Future<TransportStudent> assign(TransportStudent rider);
  Future<void> unassign({required String tenantId, required String riderId});

  /// Add this month's transport fee to fee dues (RPC, idempotent).
  Future<TransportChargeResult> chargeMonthlyFee({
    required String tenantId,
    required String month,
  });
}

class TransportRepository implements ITransportRepository {
  TransportRepository({SupabaseClient? client}) : _clientOverride = client;

  final SupabaseClient? _clientOverride;
  SupabaseClient get _client => _clientOverride ?? SupabaseService.client;

  @override
  Future<List<TransportRoute>> listRoutes({required String tenantId}) async {
    final rows = await _client
        .from('transport_routes')
        .select()
        .eq('tenant_id', tenantId)
        .order('name')
        .withNetworkTimeout();
    return (rows as List)
        .map((r) => TransportRoute.fromJson(r as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<TransportRoute> saveRoute(TransportRoute route) async {
    final payload = route.toInsertJson();
    final row = route.id.isEmpty
        ? await _client
            .from('transport_routes')
            .insert(payload)
            .select()
            .single()
            .withNetworkTimeout()
        : await _client
            .from('transport_routes')
            .update(payload)
            .eq('id', route.id)
            .eq('tenant_id', route.tenantId)
            .select()
            .single()
            .withNetworkTimeout();
    return TransportRoute.fromJson(row);
  }

  @override
  Future<void> deleteRoute(
      {required String tenantId, required String routeId}) async {
    await _client
        .from('transport_routes')
        .delete()
        .eq('id', routeId)
        .eq('tenant_id', tenantId)
        .withNetworkTimeout();
  }

  @override
  Future<List<TransportStudent>> activeRiders(
      {required String tenantId}) async {
    final rows = await _client
        .from('transport_students')
        .select('*, students(name)')
        .eq('tenant_id', tenantId)
        .eq('is_active', true)
        .order('created_at')
        .withNetworkTimeout();
    return (rows as List)
        .map((r) => TransportStudent.fromJson(r as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<TransportStudent?> riderForStudent({
    required String tenantId,
    required String studentId,
  }) async {
    final rows = await _client
        .from('transport_students')
        .select('*, students(name)')
        .eq('tenant_id', tenantId)
        .eq('student_id', studentId)
        .eq('is_active', true)
        .limit(1)
        .withNetworkTimeout();
    final list = rows as List;
    if (list.isEmpty) return null;
    return TransportStudent.fromJson(list.first as Map<String, dynamic>);
  }

  @override
  Future<TransportStudent> assign(TransportStudent rider) async {
    final row = await _client
        .from('transport_students')
        .insert(rider.toInsertJson())
        .select('*, students(name)')
        .single()
        .withNetworkTimeout();
    return TransportStudent.fromJson(row);
  }

  @override
  Future<void> unassign(
      {required String tenantId, required String riderId}) async {
    await _client
        .from('transport_students')
        .update({'is_active': false})
        .eq('id', riderId)
        .eq('tenant_id', tenantId)
        .withNetworkTimeout();
  }

  @override
  Future<TransportChargeResult> chargeMonthlyFee({
    required String tenantId,
    required String month,
  }) async {
    final res = await _client.rpc('transport_charge_monthly_fee', params: {
      'p_tenant_id': tenantId,
      'p_month': month,
    }).withNetworkTimeout();
    return TransportChargeResult.fromJson(
        Map<String, dynamic>.from(res as Map));
  }
}

/// Map structural server errors to clear Urdu (pure, unit-tested).
String transportErrorUrdu(Object error) {
  final s = error.toString();
  if (s.contains('transport route is full')) {
    return 'یہ گاڑی بھری ہوئی ہے — گنجائش پوری ہو چکی ہے';
  }
  if (s.contains('ux_transport_student_active')) {
    return 'اس طالب علم کو پہلے سے راستہ ملا ہوا ہے';
  }
  if (s.contains('missing fees.create')) {
    return 'نقل فیس شامل کرنے کے لیے فیس مقرر کرنے کی اجازت بھی چاہیے';
  }
  if (s.contains('missing transport.manage')) {
    return 'ٹرانسپورٹ کے انتظام کی اجازت نہیں ہے';
  }
  if (s.contains('23503') || s.contains('foreign key')) {
    return 'یہ ریکارڈ کسی اور جگہ استعمال ہو رہا ہے، حذف نہیں ہو سکتا';
  }
  return 'محفوظ نہیں ہو سکا — انٹرنیٹ چیک کر کے دوبارہ کوشش کریں';
}
