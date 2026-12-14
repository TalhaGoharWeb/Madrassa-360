/// Wave G NEW-C1/H1 static guards: the release pipeline must pass
/// secrets to its reusable workflows (they get none by default —
/// that is why releases could not publish), grant the permissions
/// the called workflows declare, compile-check Android in CI, and
/// migration 089 must keep its idempotent per-platform shape.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String path) => File(path).readAsStringSync();

void main() {
  final release = _read('.github/workflows/release.yaml');
  final ci = _read('.github/workflows/ci.yaml');

  test('every reusable-workflow call inherits secrets (NEW-C1)', () {
    final calls = RegExp(r'uses: \./\.github/workflows/[\w-]+\.yaml')
        .allMatches(release)
        .length;
    final inherits = 'secrets: inherit'.allMatches(release).length;
    expect(calls, 3);
    expect(
      inherits,
      calls,
      reason: 'a reusable call without secrets: inherit gets no '
          'signing/.env secrets and the release cannot publish',
    );
  });

  test('caller grants actions: write the build workflows declare', () {
    expect(release, contains('actions: write'));
    expect(release, isNot(contains('actions: read')));
    for (final wf in ['build-android.yaml', 'build-windows.yaml']) {
      expect(_read('.github/workflows/$wf'), contains('actions: write'));
    }
  });

  test('release is never cancelled in flight', () {
    expect(release, contains('cancel-in-progress: false'));
  });

  test('CI compile-checks Android with a dummy .env', () {
    expect(ci, contains('android-compile:'));
    expect(ci, contains('flutter build apk --debug'));
    expect(ci, contains('assets/.env'));
  });

  test('CI cancels stale branch runs but never tag/release runs', () {
    expect(ci, contains("!startsWith(github.ref, 'refs/tags/')"));
  });

  test('migration 089 is idempotent, ledgered, posture-preserving', () {
    final sql = _read('supabase/migrations/089_wave_g_platform_config.sql');
    expect(sql, contains('ADD COLUMN IF NOT EXISTS download_url_android'));
    expect(sql, contains('ADD COLUMN IF NOT EXISTS download_url_windows'));
    expect(sql, contains("'089_wave_g_platform_config'"));
    expect(sql, contains('ON CONFLICT DO NOTHING'));
    // No new definer surface, no RLS/policy change in this migration.
    expect(sql.toUpperCase(), isNot(contains('SECURITY DEFINER')));
    expect(sql.toUpperCase(), isNot(contains('CREATE POLICY')));
    expect(sql.toUpperCase(), isNot(contains('DROP COLUMN')));
  });
}
