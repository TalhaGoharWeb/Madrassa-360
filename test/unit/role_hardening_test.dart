/// Role-hardening contract tests (TRACK D).
///
/// These tests pin the INTENDED privilege-escalation defenses as static
/// verification of the SQL migration and Edge Function sources. They do
/// NOT execute against a live database — the runnable-against-staging
/// assertions (a junior `roles.assign` holder attempting to self-grant
/// `system_full_access` via `set_user_permission` and asserting rejection)
/// are manual staging steps in
/// `~/workspace/madrassa-360-audit/STAGING_VERIFICATION.md` §5, because
/// this repo's CI has no staging database. A vacuous placeholder test for
/// them (`expect(true, isTrue)`) was removed by REG-P2-040; it proved
/// nothing and must never come back.
///
/// What IS verified here (fail CI if the source drifts):
///  1. `set_user_permission` (036) contains the grant ceiling: a 'grant'
///     effect raises unless the CALLER effectively holds the granted code
///     (platform admins and tenant_owners bypass).
///  2. The manage-users Edge Function's bare `create_user` path requires a
///     WRITE-level right (`userCreateTenants` — users.create/users.update —
///     roles.assign, or legacy rank); `users.view` alone must not mint
///     accounts (SEC-C4b).
///  3. `AppPermissions.deactivateUsers` resolves to the canonical
///     `users.deactivate` code used by the deactivate gates.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_permissions.dart';

String _readRepoFile(String relativePath) {
  final file = File(relativePath);
  expect(file.existsSync(), isTrue,
      reason: 'expected repo file missing: $relativePath');
  return file.readAsStringSync();
}

/// Extracts the body of `CREATE OR REPLACE FUNCTION public.<name>(...)`
/// from [sql], from the `AS $$` marker to the closing `$$;`.
String _functionBody(String sql, String name) {
  final start = sql.indexOf('FUNCTION public.$name(');
  expect(start, isNot(-1), reason: 'function public.$name not found');
  final bodyStart = sql.indexOf(r'AS $$', start);
  expect(bodyStart, isNot(-1), reason: 'AS \$\$ marker not found for $name');
  final bodyEnd = sql.indexOf(r'$$;', bodyStart + 5);
  expect(bodyEnd, isNot(-1), reason: 'closing \$\$; not found for $name');
  return sql.substring(bodyStart, bodyEnd);
}

void main() {
  group('set_user_permission grant ceiling (036)', () {
    late String sql;
    late String body;

    setUpAll(() {
      sql = _readRepoFile('supabase/migrations/036_role_grant_ceilings.sql');
      // 036 redefines set_user_permission; take the LAST definition.
      final lastDef = sql.lastIndexOf('FUNCTION public.set_user_permission(');
      body = _functionBody(sql.substring(lastDef), 'set_user_permission');
    });

    test('grant effect checks the caller holds the granted code', () {
      // The ceiling: NOT tenant_has_permission(p_tenant_id, p_code)
      //  -> RAISE EXCEPTION. Without this, a junior roles.assign holder
      //  could self-grant system_full_access (the sharpest escalation
      //  vector in the shipped wizard).
      expect(
        body,
        contains('NOT public.tenant_has_permission(p_tenant_id, p_code)'),
        reason: '036 set_user_permission must verify the caller holds p_code',
      );
    });

    test('grant ceiling raises a descriptive exception', () {
      expect(
        body,
        contains('set_user_permission: you do not hold permission'),
        reason: 'ceiling violation must raise, not silently allow',
      );
    });

    test('ceiling applies to grant effects (deny/remove stay allowed)', () {
      // Shrinking privilege is safe; only 'grant' is ceiling-checked.
      expect(body, contains("IF p_effect = 'grant'"),
          reason: 'ceiling must be scoped to grant effects');
    });

    test('platform admins and tenant_owners bypass the ceiling', () {
      expect(body, contains('public.is_platform_admin()'),
          reason: 'platform admin bypass must be explicit');
      // tenant_owner bypass via membership check
      expect(body, contains("AND tm.role = 'tenant_owner'"),
          reason: 'tenant_owner bypass must be explicit');
    });

    test('entry still requires roles.assign or legacy admin', () {
      expect(
        body,
        contains("public.tenant_has_permission(p_tenant_id, 'roles.assign')"),
        reason: 'baseline roles.assign requirement must remain',
      );
    });
  });

  group('manage-users create_user write-level gate (SEC-C4b)', () {
    late String ts;

    setUpAll(() {
      ts = _readRepoFile('supabase/functions/manage-users/index.ts');
    });

    test('resolveCaller tracks users.create in a dedicated tenant set', () {
      expect(ts, contains('userCreateTenants'),
          reason: 'caller scope must distinguish create rights');
      expect(ts, contains('"users.create"'),
          reason: 'users.create permission must be resolved per tenant');
    });

    test('bare create_user requires a write-level right, not users.view', () {
      // The vulnerable pattern was: `scope.userTenants.size === 0 && ...`
      // (userTenants is populated by users.view — read-only). The fixed
      // gate must consult userCreateTenants instead. The condition sits
      // just before the "Bare auth-user creation" comment.
      final commentAt = ts.indexOf('Bare auth-user creation (no membership)');
      expect(commentAt, isNot(-1),
          reason: 'bare create_user gate comment must exist');
      final gateBlock = ts.substring(commentAt - 400, commentAt);
      expect(gateBlock, contains('userCreateTenants'),
          reason: 'bare create_user must require userCreateTenants');
      expect(gateBlock, isNot(contains('userTenants.size === 0')),
          reason:
              'bare create_user must NOT accept users.view (userTenants) alone');
    });

    test('users.view documented as read-only for create_user', () {
      expect(ts, contains('users.view       -> list_users, safety_check'),
          reason:
              'header must no longer promise create_user to users.view holders');
    });
  });

  group('deactivate permission code', () {
    test('deactivateUsers resolves to the canonical users.deactivate code', () {
      expect(AppPermissions.deactivateUsers, 'users.deactivate');
    });

    test('deactivate code is in the dotted catalog', () {
      expect(AppPermissions.allDottedCodes, contains('users.deactivate'));
    });
  });

  group('manage-users set_platform_role owner-only gate', () {
    late String ts;

    setUpAll(() {
      ts = _readRepoFile('supabase/functions/manage-users/index.ts');
    });

    test('set_platform_role refuses non-owners before touching any row', () {
      // Only a platform_owner (not platform_support) may grant/revoke
      // platform roles. The gate must be the first statement of
      // handleSetPlatformRole — before any platform_admins read/write.
      final fnAt = ts.indexOf('async function handleSetPlatformRole(');
      expect(fnAt, isNot(-1), reason: 'handleSetPlatformRole must exist');
      final head = ts.substring(fnAt, fnAt + 300);
      expect(head, contains('if (!scope.isPlatformOwner)'),
          reason: 'set_platform_role must require platform_owner');
      expect(head, contains('Only a platform owner can manage platform roles.'),
          reason: 'owner gate must refuse with a clear message');
    });

    test('revoking the last platform admin is refused', () {
      final fnAt = ts.indexOf('async function handleSetPlatformRole(');
      expect(fnAt, isNot(-1), reason: 'handleSetPlatformRole must exist');
      final body = ts.substring(fnAt);
      expect(body, contains('last_platform_admin'),
          reason: 'revoking the last platform admin must be refused');
    });
  });

  // The runnable-against-staging assertions (a junior `roles.assign`
  // holder attempting to self-grant `system_full_access` via
  // `set_user_permission` and asserting rejection) are manual staging
  // steps, NOT a CI test — a vacuous `expect(true, isTrue)` placeholder
  // for them was removed by REG-P2-040. The steps live in
  // ~/workspace/madrassa-360-audit/STAGING_VERIFICATION.md §5 ([USER]).
}
