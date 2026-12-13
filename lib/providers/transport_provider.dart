/// نقل — پروائیڈرز
/// Transport providers (Phase 15d). Bail out empty when
/// [currentTenantIdProvider] is null — never query unscoped.
/// RLS is the server-side enforcement.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/services/tenant_context.dart';
import '../data/models/transport.dart';
import '../data/repositories/transport_repository.dart';

final transportRepositoryProvider = Provider<ITransportRepository>(
  (ref) => TransportRepository(),
);

/// Routes with occupancy, name-ordered.
final transportRoutesProvider =
    FutureProvider<List<RouteOccupancy>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];
  final repo = ref.watch(transportRepositoryProvider);
  final routes = await repo.listRoutes(tenantId: tenantId);
  final riders = await repo.activeRiders(tenantId: tenantId);
  final byRoute = ridersByRoute(riders);
  return [
    for (final route in routes)
      RouteOccupancy(route: route, riders: byRoute[route.id] ?? const []),
  ];
});

/// Active riders tenant-wide (assign-picker exclusion set).
final transportRidersProvider =
    FutureProvider<List<TransportStudent>>((ref) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];
  return ref
      .watch(transportRepositoryProvider)
      .activeRiders(tenantId: tenantId);
});

/// Parent view: one child's route + stop (read-only).
final parentTransportProvider = FutureProvider.autoDispose
    .family<({TransportStudent rider, TransportRoute? route})?, String>(
        (ref, studentId) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return null;
  final repo = ref.watch(transportRepositoryProvider);
  final rider =
      await repo.riderForStudent(tenantId: tenantId, studentId: studentId);
  if (rider == null) return null;
  final routes = await repo.listRoutes(tenantId: tenantId);
  TransportRoute? route;
  for (final r in routes) {
    if (r.id == rider.routeId) route = r;
  }
  return (rider: rider, route: route);
});
