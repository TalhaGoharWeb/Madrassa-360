/// اپنے خانے — پروائیڈرز
/// Custom fields providers (phase 14g). Definitions are
/// cache-first best-effort (repository), so watching these never
/// breaks a form offline — worst case the custom section is empty.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/services/tenant_context.dart';
import '../data/models/custom_field.dart';
import '../data/repositories/custom_fields_repository.dart';

final customFieldsRepositoryProvider = Provider<ICustomFieldsRepository>(
  (ref) => CustomFieldsRepository(),
);

/// All definitions (active + deactivated) for one entity —
/// settings screen source.
final customFieldDefinitionsProvider = FutureProvider.autoDispose
    .family<List<CustomFieldDefinition>, CustomFieldEntity>(
        (ref, entity) async {
  final tenantId = ref.watch(currentTenantIdProvider);
  if (tenantId == null) return const [];
  return ref
      .watch(customFieldsRepositoryProvider)
      .listDefinitions(tenantId: tenantId, entity: entity);
});

/// Active definitions in display order — form/profile/import
/// source. Empty while loading or unavailable (honest fallback:
/// the custom section simply does not render).
final activeCustomFieldsProvider =
    Provider.family<List<CustomFieldDefinition>, CustomFieldEntity>(
        (ref, entity) {
  final definitions = ref.watch(customFieldDefinitionsProvider(entity));
  return definitions.maybeWhen(
    data: activeCustomFields,
    orElse: () => const [],
  );
});
