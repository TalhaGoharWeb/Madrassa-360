/// قسطیں — پروائیڈرز
/// Installment plan providers (Phase 15c). Bail out empty when no
/// tenant; RLS scopes guardian reads to their own child.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/services/tenant_context.dart';
import '../data/models/installments.dart';
import '../data/repositories/installments_repository.dart';

final installmentsRepositoryProvider = Provider<IInstallmentsRepository>(
  (ref) => InstallmentsRepository(),
);

/// All active plans in the tenant (dues list + alerts).
final activeInstallmentPlansProvider =
    FutureProvider<List<FeeInstallmentPlan>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];
  return ref
      .watch(installmentsRepositoryProvider)
      .activePlans(tenantId: tenantId);
});

/// Active plan for one student (fee profile / parent portal).
final studentInstallmentPlanProvider = FutureProvider.autoDispose
    .family<FeeInstallmentPlan?, String>((ref, studentId) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return null;
  return ref.watch(installmentsRepositoryProvider).activePlanForStudent(
        tenantId: tenantId,
        studentId: studentId,
      );
});
