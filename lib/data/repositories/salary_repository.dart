/// تنخواہ — ریپوزیٹری (Phase 14e, migration 072)
///
/// WRITE PATH — the atomic `salary_pay` RPC (donation_record
/// pattern, 070): expense draft→approved→posted (ledger row
/// category='salary', amount = net) + salary_payments row with
/// server-minted payslip number, one transaction, idempotent on
/// the client key, duplicate staff+month blocked server-side.
/// Paying requires connectivity — stated honestly in the UI.
///
/// READS — direct Supabase selects on `salary_payments`. RLS is
/// the enforcement (salary.view, or the staff member's own rows
/// via staff.user_id — migration 072); tenant filters here are
/// scoping, not authority.
library;

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/services/supabase_service.dart';
import '../../core/utils/network_timeout.dart';
import '../models/finance.dart';
import '../models/salary.dart';

abstract class ISalaryRepository {
  /// Payments for one 'YYYY-MM' month, newest paid first.
  Future<List<SalaryPayment>> listForMonth({
    required String tenantId,
    required String salaryMonth,
  });

  /// Full payment history of one staff member, newest month first.
  Future<List<SalaryPayment>> listForStaff({
    required String tenantId,
    required String staffId,
  });

  /// Pay one staff member's salary atomically via the RPC.
  /// [idempotencyKey] must be stable per logical attempt.
  Future<PaidSalary> paySalary({
    required String tenantId,
    required String staffId,
    required String salaryMonth,
    required int grossPaisa,
    int advancePaisa = 0,
    int absencePaisa = 0,
    int otherPaisa = 0,
    String? deductionNote,
    PaymentMethod method = PaymentMethod.cash,
    DateTime? paidOn,
    String? notes,
    required String idempotencyKey,
  });
}

class SalaryRepository implements ISalaryRepository {
  /// [client] is a test seam (donations pattern).
  SalaryRepository({SupabaseClient? client}) : _clientOverride = client;

  final SupabaseClient? _clientOverride;

  SupabaseClient get _client => _clientOverride ?? SupabaseService.client;

  static const _columns =
      'id, tenant_id, staff_id, expense_id, salary_month, gross_amount, '
      'advance_deduction, absence_deduction, other_deduction, '
      'deduction_note, net_amount, method, paid_on, status, '
      'payslip_number, notes';

  @override
  Future<List<SalaryPayment>> listForMonth({
    required String tenantId,
    required String salaryMonth,
  }) async {
    final rows = await _client
        .from('salary_payments')
        .select(_columns)
        .eq('tenant_id', tenantId)
        .eq('salary_month', salaryMonth)
        .order('paid_on', ascending: false)
        .order('created_at', ascending: false)
        .withNetworkTimeout();
    return (rows as List)
        .map((r) => SalaryPayment.fromJson(r as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<List<SalaryPayment>> listForStaff({
    required String tenantId,
    required String staffId,
  }) async {
    final rows = await _client
        .from('salary_payments')
        .select(_columns)
        .eq('tenant_id', tenantId)
        .eq('staff_id', staffId)
        .order('salary_month', ascending: false)
        .limit(60)
        .withNetworkTimeout();
    return (rows as List)
        .map((r) => SalaryPayment.fromJson(r as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<PaidSalary> paySalary({
    required String tenantId,
    required String staffId,
    required String salaryMonth,
    required int grossPaisa,
    int advancePaisa = 0,
    int absencePaisa = 0,
    int otherPaisa = 0,
    String? deductionNote,
    PaymentMethod method = PaymentMethod.cash,
    DateTime? paidOn,
    String? notes,
    required String idempotencyKey,
  }) async {
    final res = await _client.rpc('salary_pay', params: {
      'p_tenant_id': tenantId,
      'p_staff_id': staffId,
      'p_salary_month': salaryMonth,
      'p_gross_paisa': grossPaisa,
      'p_advance_paisa': advancePaisa,
      'p_absence_paisa': absencePaisa,
      'p_other_paisa': otherPaisa,
      'p_deduction_note': deductionNote,
      'p_method': method.dbValue,
      'p_paid_on':
          (paidOn ?? DateTime.now()).toIso8601String().substring(0, 10),
      'p_notes': notes,
      'p_idempotency_key': idempotencyKey,
    }).withNetworkTimeout();
    return PaidSalary.fromJson(Map<String, dynamic>.from(res as Map));
  }
}
