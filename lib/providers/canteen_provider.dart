/// کینٹین — پروائیڈرز
/// Canteen providers (Phase 15d). Bail out empty when
/// [currentTenantIdProvider] is null — never query unscoped.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/services/tenant_context.dart';
import '../data/models/canteen.dart';
import '../data/repositories/canteen_repository.dart';
import '../presentation/screens/daily_records/daily_record_widgets.dart'
    show recordToday;

final canteenRepositoryProvider = Provider<ICanteenRepository>(
  (ref) => CanteenRepository(),
);

final canteenItemsProvider = FutureProvider<List<CanteenItem>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];
  return ref.watch(canteenRepositoryProvider).listItems(tenantId: tenantId);
});

/// Today's sales, newest first.
final canteenTodaySalesProvider =
    FutureProvider<List<CanteenSale>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];
  return ref.watch(canteenRepositoryProvider).salesForDate(
        tenantId: tenantId,
        date: recordToday(),
      );
});
