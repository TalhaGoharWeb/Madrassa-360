#!/usr/bin/env python3
"""Version copies must agree with version.json (deep audit WIN-M, Wave G NEW-H2).

Copies checked (every place the version is duplicated):
  pubspec.yaml, windows/runner/Runner.rc (string + number fallbacks),
  installer/madrassa360.iss (Version + Build defines),
  lib/core/update/app_version.dart kFallbackAppVersion (version+build),
  lib/core/config/app_config.dart appBuildNumber.
Derived copies (must stay derivations, not new literals — NEW-H2
reduced the hand-synced chain):
  lib/main.dart kAppVersion, lib/core/backup/backup_service.dart
  kBackupAppVersion, AppConfig.appVersion — all = kFallbackAppVersion.
Drift guards:
  FLUTTER_VERSION identical in all four workflows and named in
  docs/DEPLOYMENT.md; iOS/macOS Info.plist use $(FLUTTER_BUILD_NAME)
  (their pbxproj MARKETING_VERSION/CURRENT_PROJECT_VERSION literals
  are template defaults Flutter overrides at build time — not copies).
Exit 1 with a clear message on any mismatch.
"""
import json, re, sys
from pathlib import Path

root = Path(__file__).resolve().parent.parent
v = json.loads((root / 'version.json').read_text())
version, build = v['version'], v['build']
errors = []

if not re.fullmatch(r'\d+\.\d+\.\d+', str(version)):
    errors.append(f"version.json version {version!r} is not X.Y.Z")
if not isinstance(build, int) or build < 1:
    errors.append(f"version.json build {build!r} is not a positive int")

def check(path, pattern, want, label):
    text = (root / path).read_text()
    m = re.search(pattern, text, re.M)
    if not m or m.group(1) != want:
        errors.append(f"{label} {m.group(1) if m else '?'} != {want}")
    return text

check('pubspec.yaml', r'^version:\s*(\S+)', f'{version}+{build}',
      'pubspec.yaml version')
check('windows/runner/Runner.rc', r'VERSION_AS_STRING\s+"([^"]+)"', version,
      'Runner.rc VERSION_AS_STRING')
check('installer/madrassa360.iss', r'#define Version "([^"]+)"', version,
      'installer Version')
check('windows/runner/Runner.rc', r'#define VERSION_AS_NUMBER ([0-9,]+)',
      ','.join(version.split('.')) + f',{build}',
      'Runner.rc VERSION_AS_NUMBER')
check('installer/madrassa360.iss', r'#define Build "(\d+)"', str(build),
      'installer Build')
# kFallbackAppVersion carries +build since Wave G: compareSemver
# compares build numbers, so a build-only release must be visible.
check('lib/core/update/app_version.dart',
      r"kFallbackAppVersion = '([^']+)'", f'{version}+{build}',
      'app_version.dart kFallbackAppVersion')
check('lib/core/config/app_config.dart',
      r"appBuildNumber = '(\d+)'", str(build),
      'app_config.dart appBuildNumber')

# Derived copies: fail if someone reintroduces a hand-synced literal.
for path, name in [('lib/main.dart', 'kAppVersion'),
                   ('lib/core/backup/backup_service.dart', 'kBackupAppVersion'),
                   ('lib/core/config/app_config.dart', 'appVersion')]:
    text = (root / path).read_text()
    if not re.search(rf'{name} = kFallbackAppVersion;', text):
        errors.append(f'{path} {name} must derive from kFallbackAppVersion '
                      '(no hand-synced literal)')

# Flutter pin must be identical everywhere it is named.
flutter_versions = {}
for wf in ['ci.yaml', 'coverage.yaml', 'build-android.yaml',
           'build-windows.yaml']:
    text = (root / '.github/workflows' / wf).read_text()
    m = re.search(r"FLUTTER_VERSION:\s*'([^']+)'", text)
    flutter_versions[wf] = m.group(1) if m else None
if len(set(flutter_versions.values())) != 1 or None in flutter_versions.values():
    errors.append(f'FLUTTER_VERSION drift across workflows: {flutter_versions}')
else:
    fv = next(iter(flutter_versions.values()))
    deployment = (root / 'docs/DEPLOYMENT.md').read_text()
    if fv not in deployment:
        errors.append(f'docs/DEPLOYMENT.md does not name Flutter {fv} '
                      '(docs drift)')

# iOS/macOS take the version from Flutter build settings, not literals.
for plist in ['ios/Runner/Info.plist', 'macos/Runner/Info.plist']:
    if '$(FLUTTER_BUILD_NAME)' not in (root / plist).read_text():
        errors.append(f'{plist} must use $(FLUTTER_BUILD_NAME)')

if errors:
    print('VERSION MISMATCH:')
    [print(' -', e) for e in errors]
    sys.exit(1)
print(f'versions consistent: {version}+{build}')
