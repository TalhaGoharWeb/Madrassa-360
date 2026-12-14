/// Function-redefinition guard (Wave E, deep audit 2026-12-14).
///
/// Migrations 085/086 redefined functions from OLDER bodies and
/// silently dropped hardening that an intermediate migration had
/// added, re-opening fixed findings live:
///   * 083 raised the certificate serial suffix 4 hex
///     (md5(random())) -> 10 hex (md5(gen_random_uuid())); 086
///     redefined certificate_mint from the 079 body for
///     idempotency and the suffix went back to 4 hex. 086 also
///     dropped 085's issued_on bounds guard the same way.
///   * 085 bound sync dedupe replay to applied_by; 086 redefined
///     sync_apply_idempotent from the 084 body (FK-defer outcome)
///     and the applied_by binding vanished.
///   * 083 gated the central helpers on session_aal_satisfied() +
///     caller_must_change_password(), but re-asserted
///     user_is_tenant_admin WITHOUT them, so is_tenant_admin
///     (16 policies + 6 RPCs) bypassed aal2/must-change.
///   * provision_role_templates / ensure_member_scope_rows were
///     only REVOKE ... FROM PUBLIC; Supabase's default explicit
///     anon grant survives that, leaving unauthenticated write
///     RPCs.
///
/// This guard parses every supabase/migrations/*.sql in filename
/// order, takes the LATEST definition of each security-critical
/// function, and asserts the hardening markers are present in
/// that latest body. A future migration that redefines one of
/// these from a stale body fails CI here instead of shipping.
///
/// Markers are semantic substrings/regexes, not exact formatting,
/// and SQL comments are stripped before matching so a comment
/// mentioning the old pattern neither trips nor satisfies a
/// marker. The matcher is unit-tested below against synthetic
/// regressed/hardened chains (planted-violation proof), so a
/// parser edit cannot silently blind the guard.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// One migration file's name + SQL text.
typedef MigrationFile = ({String name, String sql});

/// One CREATE [OR REPLACE] FUNCTION definition found in a file.
typedef FunctionDef = ({
  String name,
  String file,
  String header, // CREATE ... up to the body opener (definer check)
  String body, // dollar-quoted body, comments stripped
});

final _createFn = RegExp(
  r'CREATE\s+(?:OR\s+REPLACE\s+)?FUNCTION\s+(?:public\.)?(\w+)\s*\(',
  caseSensitive: false,
);
final _dollarTag = RegExp(r'\$[A-Za-z_][A-Za-z0-9_]*\$|\$\$');

/// Strip -- line comments and /* */ block comments. String
/// literals containing '--' would be mangled; none of the
/// guarded bodies have one, and mangling can only remove text,
/// never invent a marker.
String _stripComments(String sql) {
  final noBlock = sql.replaceAll(RegExp(r'/\*.*?\*/', dotAll: true), ' ');
  return noBlock.replaceAll(RegExp(r'--[^\n]*'), '');
}

/// Extract every function definition in [file], in file order.
/// Handles $$ and $tag$ quoting; a body may contain other dollar
/// tags, only the matching tag closes it.
List<FunctionDef> _defsIn(MigrationFile file) {
  final sql = _stripComments(file.sql);
  final out = <FunctionDef>[];
  for (final m in _createFn.allMatches(sql)) {
    final tagMatch = _dollarTag.firstMatch(sql.substring(m.end));
    if (tagMatch == null) continue; // e.g. LANGUAGE C, no body
    final tag = tagMatch.group(0)!;
    final bodyStart = m.end + tagMatch.end;
    final bodyEnd = sql.indexOf(tag, bodyStart);
    if (bodyEnd < 0) continue;
    out.add((
      name: m.group(1)!.toLowerCase(),
      file: file.name,
      header: sql.substring(m.start, bodyStart),
      body: sql.substring(bodyStart, bodyEnd),
    ));
  }
  return out;
}

/// Latest definition per function name across the ordered chain.
Map<String, FunctionDef> _latestDefs(List<MigrationFile> chain) {
  final latest = <String, FunctionDef>{};
  for (final file in chain) {
    for (final def in _defsIn(file)) {
      latest[def.name] = def;
    }
  }
  return latest;
}

/// True if some migration REVOKEs [fn] FROM anon (a REVOKE FROM
/// PUBLIC alone does NOT count: Supabase's default explicit anon
/// grant survives it — audit N-3 root cause).
bool _revokedFromAnon(List<MigrationFile> chain, String fn) {
  for (final file in chain) {
    for (final stmt in _stripComments(file.sql).split(';')) {
      final s = stmt.toLowerCase();
      if (s.contains('revoke') &&
          s.contains(fn) &&
          RegExp(r'\bfrom\b[^;]*\banon\b').hasMatch(s)) {
        return true;
      }
    }
  }
  return false;
}

// ── Hardening markers ──────────────────────────────────────────
// aal gate: the 083 helper, or an inline aal claim check.
final _aalMarker = RegExp(
  r'session_aal_satisfied\s*\(\)|auth\.jwt\(\)\s*->>\s*'
  "'aal'",
  caseSensitive: false,
);
// must-change gate: the 083 helper, or a direct flag check.
final _mustChangeMarker = RegExp(
  r'caller_must_change_password\s*\(|must_change_password\b',
  caseSensitive: false,
);

/// All guard violations in [chain], each prefixed with the
/// function/rule it belongs to. Empty = hardened.
List<String> guardViolations(List<MigrationFile> chain) {
  final violations = <String>[];
  final latest = _latestDefs(chain);

  void requireBody(
    String fn,
    bool Function(String body) ok,
    String what,
  ) {
    final def = latest[fn];
    if (def == null) {
      violations.add('$fn: no definition found in migrations');
    } else if (!ok(def.body)) {
      violations.add(
        '$fn: latest body (${def.file}) missing $what',
      );
    }
  }

  bool hasAalAndMustChange(String body) =>
      _aalMarker.hasMatch(body) && _mustChangeMarker.hasMatch(body);

  // certificate_mint (083 SEC-M3 entropy + 085 issued_on bounds;
  // both dropped by 086's stale-body redefinition).
  requireBody(
    'certificate_mint',
    (b) => !RegExp(r'md5\s*\(\s*random\s*\(', caseSensitive: false).hasMatch(b),
    'entropy: still uses md5(random()...) serial suffix',
  );
  requireBody(
    'certificate_mint',
    (b) =>
        RegExp(r',\s*1\s*,\s*10\s*\)').hasMatch(b) ||
        b.toLowerCase().contains('gen_random_bytes(5)'),
    'entropy: no 10-hex serial suffix '
        '(substr(..., 1, 10) / gen_random_bytes(5))',
  );
  requireBody(
    'certificate_mint',
    (b) =>
        b.toLowerCase().contains('issued_on out of bounds') ||
        RegExp(
          r'current_date\s*-\s*730|interval\s+'
          "'2 years'",
          caseSensitive: false,
        ).hasMatch(b),
    'issued_on bounds guard (085)',
  );

  // sync_apply_idempotent (085 applied_by replay binding; dropped
  // by 086's 084-based redefinition).
  requireBody(
    'sync_apply_idempotent',
    (b) => RegExp(
      r'applied_by\s+(is\s+distinct\s+from|<>|!=)\s*auth\.uid\(\)',
      caseSensitive: false,
    ).hasMatch(b),
    'applied_by replay binding (085)',
  );

  // Central authz helpers (083 SEC-M1/M2 aal + must-change).
  // user_is_tenant_admin was re-asserted in 083 WITHOUT the gates
  // (audit N-2); is_tenant_admin delegates to it, so either the
  // delegation or direct gates must be in its latest body.
  requireBody(
    'user_is_tenant_admin',
    hasAalAndMustChange,
    'aal + must-change gates (083 helpers)',
  );
  requireBody(
    'is_tenant_admin',
    (b) =>
        b.toLowerCase().contains('user_is_tenant_admin(') ||
        hasAalAndMustChange(b),
    'delegation to gated user_is_tenant_admin '
        'or direct aal + must-change gates',
  );
  requireBody(
    'tenant_has_permission',
    hasAalAndMustChange,
    'aal + must-change gates (083)',
  );
  requireBody(
    'is_tenant_member',
    hasAalAndMustChange,
    'aal + must-change gates (083)',
  );

  // Unauthenticated write RPCs (audit N-3): an explicit anon
  // revoke must exist somewhere in the chain.
  for (final fn in ['provision_role_templates', 'ensure_member_scope_rows']) {
    if (!_revokedFromAnon(chain, fn)) {
      violations.add(
        '$fn: no REVOKE ... FROM anon in any migration '
        '(REVOKE FROM PUBLIC does not remove the anon grant)',
      );
    }
  }

  // Future-proofing (migrations >= 087): every SECURITY DEFINER
  // function a new migration defines must not be left with
  // Supabase's default anon EXECUTE grant. Satisfied by a
  // same-file REVOKE FROM anon, or by an earlier revoke (CREATE
  // OR REPLACE preserves the ACL). Genuinely anon-callable
  // definers must be added to _anonCallableAllowlist with a
  // reason, in the same change that introduces them.
  for (final file in chain) {
    final num = int.tryParse(file.name.split('_').first) ?? 0;
    if (num < 87) continue;
    for (final def in _defsIn(file)) {
      if (!def.header.toLowerCase().contains('security definer')) {
        continue;
      }
      if (_anonCallableAllowlist.contains(def.name)) continue;
      final sameFile = _revokedFromAnon([file], def.name);
      final earlier = _revokedFromAnon(
        chain.where((f) => f.name.compareTo(file.name) < 0).toList(),
        def.name,
      );
      if (!sameFile && !earlier) {
        violations.add(
          '${def.name}: SECURITY DEFINER defined in ${file.name} '
          'with no REVOKE ... FROM anon (same file or earlier)',
        );
      }
    }
  }

  return violations;
}

/// Definer functions deliberately callable by anon. Empty today:
/// public verify paths live in Edge Functions, not definer RPCs.
const _anonCallableAllowlist = <String>{};

List<MigrationFile> _realChain() {
  final files = Directory('supabase/migrations')
      .listSync()
      .whereType<File>()
      .where((f) => f.path.endsWith('.sql'))
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  return [
    for (final f in files)
      (
        name: f.uri.pathSegments.last,
        sql: f.readAsStringSync(),
      ),
  ];
}

void main() {
  final violations = guardViolations(_realChain());

  List<String> forFn(String fn) =>
      violations.where((v) => v.startsWith('$fn:')).toList();

  group('latest-body hardening markers (real migration chain)', () {
    for (final fn in [
      'certificate_mint',
      'sync_apply_idempotent',
      'user_is_tenant_admin',
      'is_tenant_admin',
      'tenant_has_permission',
      'is_tenant_member',
      'provision_role_templates',
      'ensure_member_scope_rows',
    ]) {
      test('$fn latest definition keeps its hardening', () {
        expect(forFn(fn), isEmpty, reason: forFn(fn).join('\n'));
      });
    }

    test('definer functions in migrations >= 087 revoke anon', () {
      final general = violations
          .where((v) => v.contains('SECURITY DEFINER defined in'))
          .toList();
      expect(general, isEmpty, reason: general.join('\n'));
    });
  });

  group('sensitivity: planted regressions are caught', () {
    // A hardened baseline chain; each case appends ONE stale-body
    // redefinition (the 086 pattern) and expects the guard to
    // name that function.
    const hardened = <MigrationFile>[
      (
        name: '083_hardened.sql',
        sql: r'''
CREATE OR REPLACE FUNCTION public.certificate_mint()
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER AS $$
BEGIN
  IF v_issued > CURRENT_DATE OR v_issued < CURRENT_DATE - 730 THEN
    RAISE EXCEPTION 'issued_on out of bounds';
  END IF;
  RETURN upper(substr(md5(gen_random_uuid()::text), 1, 10));
END;
$$;
CREATE OR REPLACE FUNCTION public.sync_apply_idempotent()
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER AS $$
BEGIN
  IF v_existing.applied_by IS DISTINCT FROM auth.uid() THEN
    RETURN jsonb_build_object('ok', false);
  END IF;
  RETURN v_existing.result;
END;
$$;
CREATE OR REPLACE FUNCTION public.user_is_tenant_admin(UUID, UUID)
RETURNS BOOLEAN LANGUAGE sql SECURITY DEFINER AS $$
  SELECT public.session_aal_satisfied()
     AND NOT public.caller_must_change_password($1)
     AND EXISTS (SELECT 1 FROM public.tenant_memberships);
$$;
CREATE OR REPLACE FUNCTION public.is_tenant_admin(UUID)
RETURNS BOOLEAN LANGUAGE sql SECURITY DEFINER AS $$
  SELECT public.user_is_tenant_admin($1, auth.uid());
$$;
CREATE OR REPLACE FUNCTION public.tenant_has_permission(UUID, TEXT)
RETURNS BOOLEAN LANGUAGE sql SECURITY DEFINER AS $$
  SELECT public.session_aal_satisfied()
     AND NOT public.caller_must_change_password($1);
$$;
CREATE OR REPLACE FUNCTION public.is_tenant_member(UUID)
RETURNS BOOLEAN LANGUAGE sql SECURITY DEFINER AS $$
  SELECT public.session_aal_satisfied()
     AND NOT public.caller_must_change_password($1);
$$;
REVOKE ALL ON FUNCTION public.provision_role_templates(UUID)
  FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.ensure_member_scope_rows(UUID, UUID)
  FROM PUBLIC, anon;
''',
      ),
    ];

    test('hardened baseline passes clean', () {
      expect(guardViolations(hardened), isEmpty);
    });

    test('stale certificate_mint (4-hex) is caught', () {
      final v = guardViolations([
        ...hardened,
        (
          name: '099_stale.sql',
          sql: r'''
CREATE OR REPLACE FUNCTION public.certificate_mint()
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER AS $$
BEGIN
  RETURN upper(substr(md5(random()::text), 1, 4));
END;
$$;
''',
        ),
      ]);
      expect(v.where((e) => e.startsWith('certificate_mint:')), isNotEmpty);
    });

    test('stale sync_apply_idempotent (no applied_by) is caught', () {
      final v = guardViolations([
        ...hardened,
        (
          name: '099_stale.sql',
          sql: r'''
CREATE OR REPLACE FUNCTION public.sync_apply_idempotent()
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER AS $$
BEGIN
  RETURN v_existing.result;
END;
$$;
''',
        ),
      ]);
      expect(
          v.where((e) => e.startsWith('sync_apply_idempotent:')), isNotEmpty);
    });

    test('ungated user_is_tenant_admin is caught', () {
      final v = guardViolations([
        ...hardened,
        (
          name: '099_stale.sql',
          sql: r'''
CREATE OR REPLACE FUNCTION public.user_is_tenant_admin(UUID, UUID)
RETURNS BOOLEAN LANGUAGE sql SECURITY DEFINER AS $$
  SELECT EXISTS (SELECT 1 FROM public.platform_admins);
$$;
''',
        ),
      ]);
      expect(v.where((e) => e.startsWith('user_is_tenant_admin:')), isNotEmpty);
    });

    test('new definer without anon revoke (>= 087) is caught', () {
      final v = guardViolations([
        ...hardened,
        (
          name: '099_new.sql',
          sql: r'''
CREATE OR REPLACE FUNCTION public.brand_new_rpc()
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER AS $$
BEGIN
END;
$$;
''',
        ),
      ]);
      expect(v.where((e) => e.startsWith('brand_new_rpc:')), isNotEmpty);
    });

    test('new definer WITH same-file anon revoke passes', () {
      final v = guardViolations([
        ...hardened,
        (
          name: '099_new.sql',
          sql: r'''
CREATE OR REPLACE FUNCTION public.brand_new_rpc()
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER AS $$
BEGIN
END;
$$;
REVOKE ALL ON FUNCTION public.brand_new_rpc() FROM PUBLIC, anon;
''',
        ),
      ]);
      expect(v, isEmpty);
    });
  });
}
