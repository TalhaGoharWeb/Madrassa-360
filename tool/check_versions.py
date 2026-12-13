#!/usr/bin/env python3
"""Version copies must agree with version.json (deep audit WIN-M).

Copies checked (every place the version is duplicated):
  pubspec.yaml, windows/runner/Runner.rc (string + number fallbacks),
  installer/madrassa360.iss (Version + Build defines),
  lib/main.dart kAppVersion, lib/core/update/app_version.dart fallback.
Exit 1 with a clear message on any mismatch.
"""
import json, re, sys
from pathlib import Path

root = Path(__file__).resolve().parent.parent
v = json.loads((root / 'version.json').read_text())
version, build = v['version'], v['build']
errors = []

pub = (root / 'pubspec.yaml').read_text()
m = re.search(r'^version:\s*(\S+)', pub, re.M)
if not m or m.group(1) != f'{version}+{build}':
    errors.append(f"pubspec.yaml version {m.group(1) if m else '?'} != {version}+{build}")

rc = (root / 'windows/runner/Runner.rc').read_text()
m = re.search(r'VERSION_AS_STRING\s+"([^"]+)"', rc)
if not m or m.group(1) != version:
    errors.append(f"Runner.rc VERSION_AS_STRING {m.group(1) if m else '?'} != {version}")

iss = (root / 'installer/madrassa360.iss').read_text()
m = re.search(r'#define Version "([^"]+)"', iss)
if not m or m.group(1) != version:
    errors.append(f"installer Version {m.group(1) if m else '?'} != {version}")

m = re.search(r'#define VERSION_AS_NUMBER ([0-9,]+)', rc)
want_num = ','.join(version.split('.')) + f',{build}'
if not m or m.group(1) != want_num:
    errors.append(f"Runner.rc VERSION_AS_NUMBER {m.group(1) if m else '?'} != {want_num}")

m = re.search(r'#define Build "(\d+)"', iss)
if not m or m.group(1) != str(build):
    errors.append(f"installer Build {m.group(1) if m else '?'} != {build}")

main_dart = (root / 'lib/main.dart').read_text()
m = re.search(r"kAppVersion = '([^']+)'", main_dart)
if not m or m.group(1) != f'{version}+{build}':
    errors.append(f"lib/main.dart kAppVersion {m.group(1) if m else '?'} != {version}+{build}")

app_version = (root / 'lib/core/update/app_version.dart').read_text()
m = re.search(r"kFallbackAppVersion = '([^']+)'", app_version)
if not m or m.group(1) != version:
    errors.append(f"app_version.dart kFallbackAppVersion {m.group(1) if m else '?'} != {version}")

if errors:
    print('VERSION MISMATCH:')
    [print(' -', e) for e in errors]
    sys.exit(1)
print(f'versions consistent: {version}+{build}')
