// Wave 4 mop-up (W4M) — REG-P2-009 residual: module gating fails closed.
//
// [buildNavTabs] (lib/core/config/role_config.dart) and
// [isModuleEnabledProvider] (lib/providers/tenant_branding_provider.dart)
// both treated a null module set ("still loading") as everything-enabled.
// The dashboards were fixed in Wave 4 (W4C); these tests pin the same
// fail-closed behaviour for the two remaining call sites: null → hidden.
//
// Hermetic: the module set is supplied by overriding
// [tenantModulesProvider]; no Supabase or network is touched.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/providers/tenant_branding_provider.dart';

void main() {
  group('isModuleEnabledProvider fails closed (REG-P2-009)', () {
    test('null module set (still loading) hides every module', () async {
      final pending = Completer<Set<String>>();
      final container = ProviderContainer(overrides: [
        tenantModulesProvider.overrideWith((ref) => pending.future),
      ]);
      addTearDown(container.dispose);

      expect(container.read(isModuleEnabledProvider('students')), isFalse);
      expect(container.read(isModuleEnabledProvider('fees')), isFalse);

      // Once the set loads, gating follows its contents.
      pending.complete({'students'});
      await container.read(tenantModulesProvider.future);
      expect(container.read(isModuleEnabledProvider('students')), isTrue);
      expect(container.read(isModuleEnabledProvider('fees')), isFalse);
    });

    test('loaded empty set hides every module', () {
      final container = ProviderContainer(overrides: [
        tenantModulesProvider.overrideWith((ref) async => <String>{}),
      ]);
      addTearDown(container.dispose);

      expect(container.read(isModuleEnabledProvider('students')), isFalse);
    });
  });
}
