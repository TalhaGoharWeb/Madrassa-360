/// تنخواہ — پروائیڈرز (Phase 14e)
///
/// Bails out empty when [currentTenantIdProvider] is null — the
/// client never queries unscoped. RLS is the server enforcement.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/services/tenant_context.dart';
import '../data/models/salary.dart';
import '../data/models/staff.dart';
import '../data/repositories/salary_repository.dart';
import 'staff_provider.dart';

final salaryRepositoryProvider = Provider<ISalaryRepository>(
  (ref) => SalaryRepository(),
);

/// Staff rows + payments for one 'YYYY-MM' month, joined for the
/// salary home. Inactive staff appear only when they were paid
/// that month (final settlement stays visible).
final salaryMonthProvider = FutureProvider.autoDispose
    .family<List<StaffSalaryRow>, String>((ref, salaryMonth) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const <StaffSalaryRow>[];
  final repo = ref.watch(salaryRepositoryProvider);
  final results = await Future.wait([
    ref.watch(allStaffProvider.future),
    repo.listForMonth(tenantId: tenantId, salaryMonth: salaryMonth),
  ]);
  final staff = results[0] as List<Staff>;
  final payments = results[1] as List<SalaryPayment>;
  final byStaff = <String, SalaryPayment>{
    for (final p in payments)
      if (p.isPosted) p.staffId: p,
  };
  final rows = <StaffSalaryRow>[
    for (final s in staff)
      if (s.isActive || byStaff.containsKey(s.id))
        StaffSalaryRow(staff: s, payment: byStaff[s.id]),
  ];
  rows.sort((a, b) => a.staff.name.compareTo(b.staff.name));
  return rows;
});

/// Payment history of one staff member (staff detail dialog).
final salaryHistoryProvider = FutureProvider.autoDispose
    .family<List<SalaryPayment>, String>((ref, staffId) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const <SalaryPayment>[];
  return ref
      .watch(salaryRepositoryProvider)
      .listForStaff(tenantId: tenantId, staffId: staffId);
});
