/// قسطیں — ریپوزیٹری
/// Installment plans repository (Phase 15c, migration 077).
///
/// Direct Supabase writes, RLS-enforced (daily-records pattern):
/// creating/cancelling a plan requires connectivity, stated in UI.
/// Plan + installments are inserted in two steps; if the schedule
/// insert fails the plan row is cancelled so no orphan active plan
/// blocks a retry (partial unique index). Errors throw — never a
/// fake success.
library;

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/services/supabase_service.dart';
import '../../core/utils/network_timeout.dart';
import '../../core/utils/paged_query.dart';
import '../models/installments.dart';

abstract class IInstallmentsRepository {
  /// Active plans for the tenant, installments embedded.
  Future<List<FeeInstallmentPlan>> activePlans({required String tenantId});

  /// Active plan for one student, or null.
  Future<FeeInstallmentPlan?> activePlanForStudent({
    required String tenantId,
    required String studentId,
  });

  /// Create a plan + schedule. [baselinePaidPaisa] is the student's
  /// current sum of fees.amount_paid (paisa) — progress derives
  /// from future amount_paid growth, never double-counted.
  Future<FeeInstallmentPlan> createPlan({
    required String tenantId,
    required String studentId,
    required int totalPaisa,
    required int baselinePaidPaisa,
    required List<FeeInstallment> schedule,
    String? note,
  });

  Future<void> cancelPlan({required String planId});
}

class InstallmentsRepository implements IInstallmentsRepository {
  InstallmentsRepository({SupabaseClient? client}) : _clientOverride = client;

  final SupabaseClient? _clientOverride;
  SupabaseClient get _client => _clientOverride ?? SupabaseService.client;

  static const _select = '*, fee_installments(id, seq, amount_paisa, due_on)';

  @override
  Future<List<FeeInstallmentPlan>> activePlans(
      {required String tenantId}) async {
    return fetchAllPages(
      (from, to) => _client
          .from('fee_installment_plans')
          .select(_select)
          .eq('tenant_id', tenantId)
          .eq('status', 'active')
          .order('id')
          .range(from, to),
      FeeInstallmentPlan.fromJson,
    );
  }

  @override
  Future<FeeInstallmentPlan?> activePlanForStudent({
    required String tenantId,
    required String studentId,
  }) async {
    final rows = await _client
        .from('fee_installment_plans')
        .select(_select)
        .eq('tenant_id', tenantId)
        .eq('student_id', studentId)
        .eq('status', 'active')
        .limit(1)
        .withNetworkTimeout();
    final list = rows as List;
    if (list.isEmpty) return null;
    return FeeInstallmentPlan.fromJson(list.first as Map<String, dynamic>);
  }

  @override
  Future<FeeInstallmentPlan> createPlan({
    required String tenantId,
    required String studentId,
    required int totalPaisa,
    required int baselinePaidPaisa,
    required List<FeeInstallment> schedule,
    String? note,
  }) async {
    final inserted = await _client
        .from('fee_installment_plans')
        .insert({
          'tenant_id': tenantId,
          'student_id': studentId,
          'total_paisa': totalPaisa,
          'baseline_paid_paisa': baselinePaidPaisa,
          'installment_count': schedule.length,
          'note': note,
          'created_by': _client.auth.currentUser?.id,
        })
        .select()
        .single()
        .withNetworkTimeout();
    final planId = inserted['id'] as String;
    try {
      await _client.from('fee_installments').insert([
        for (final s in schedule)
          {
            'tenant_id': tenantId,
            'plan_id': planId,
            'seq': s.seq,
            'amount_paisa': s.amountPaisa,
            'due_on': installmentDateStr(s.dueOn),
          },
      ]).withNetworkTimeout();
    } catch (_) {
      // Roll the orphan back to cancelled so the student is not
      // blocked by the one-active-plan index on retry.
      try {
        await _client
            .from('fee_installment_plans')
            .update({'status': 'cancelled'})
            .eq('id', planId)
            .withNetworkTimeout();
      } catch (_) {}
      rethrow;
    }
    final plan =
        await activePlanForStudent(tenantId: tenantId, studentId: studentId);
    if (plan == null) {
      throw StateError('قسط منصوبہ محفوظ نہیں ہو سکا');
    }
    return plan;
  }

  @override
  Future<void> cancelPlan({required String planId}) async {
    await _client
        .from('fee_installment_plans')
        .update({'status': 'cancelled'})
        .eq('id', planId)
        .withNetworkTimeout();
  }
}
