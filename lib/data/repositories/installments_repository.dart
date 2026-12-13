/// قسطیں — ریپوزیٹری
/// Installment plans repository (Phase 15c, migration 077).
///
/// Direct Supabase writes, RLS-enforced (daily-records pattern):
/// creating/cancelling a plan requires connectivity, stated in UI.
/// SYNC-H6: plan + schedule are created by ONE atomic RPC
/// (fee_installment_plan_create, migration 086) with an idempotency
/// key — the old two-step insert could orphan an active plan when
/// the schedule insert timed out after committing (the compensating
/// cancel then killed a good plan), or report failure for a plan
/// that actually existed. Errors throw — never a fake success.
library;

import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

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
  /// [idempotencyKey] stable per logical attempt (dialog holds one
  /// until success); timeout retries replay it and get the original
  /// plan back instead of an orphan/duplicate.
  Future<FeeInstallmentPlan> createPlan({
    required String tenantId,
    required String studentId,
    required int totalPaisa,
    required int baselinePaidPaisa,
    required List<FeeInstallment> schedule,
    String? note,
    String? idempotencyKey,
  });

  Future<void> cancelPlan({required String planId});
}

class InstallmentsRepository implements IInstallmentsRepository {
  InstallmentsRepository({SupabaseClient? client}) : _clientOverride = client;

  final SupabaseClient? _clientOverride;
  SupabaseClient get _client => _clientOverride ?? SupabaseService.client;

  static const _select = '*, fee_installments(id, seq, amount_paisa, due_on)';

  @override
  Future<List<FeeInstallmentPlan>> activePlans({
    required String tenantId,
  }) async {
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
    String? idempotencyKey,
  }) async {
    final key = idempotencyKey ?? const Uuid().v4();
    Future<dynamic> call() => _client.rpc(
          'fee_installment_plan_create',
          params: {
            'p_tenant_id': tenantId,
            'p_student_id': studentId,
            'p_total_paisa': totalPaisa,
            'p_baseline_paid_paisa': baselinePaidPaisa,
            'p_schedule': [
              for (final s in schedule)
                {
                  'seq': s.seq,
                  'amount_paisa': s.amountPaisa,
                  'due_on': installmentDateStr(s.dueOn),
                },
            ],
            'p_note': note,
            'p_idempotency_key': key,
          },
        ).withNetworkTimeout();
    try {
      await call();
    } on TimeoutException {
      // Timeout ≠ failure: replay the same key; 086 returns the
      // original plan if the first attempt committed.
      await call();
    }
    final plan = await activePlanForStudent(
      tenantId: tenantId,
      studentId: studentId,
    );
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
