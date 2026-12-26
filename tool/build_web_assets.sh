#!/usr/bin/env bash
# Regenerate the vendored Drift Wasm web assets in web/:
#   web/sqlite3.wasm    — downloaded from the simolus3/sqlite3.dart
#                         GitHub release matching the sqlite3 version
#                         resolved in pubspec.lock, sha256-verified
#                         against the release asset digest.
#   web/drift_worker.js — compiled from tool/drift_worker.dart
#                         against the drift version in pubspec.lock.
# See tool/web_assets.md. Run from the repo root after any drift /
# sqlite3 upgrade; commit both regenerated files together.
set -euo pipefail
cd "$(dirname "$0")/.."

SQLITE3_VERSION="$(awk '/^  sqlite3:/{f=1} f && /version:/{gsub(/"/,"",$2); print $2; exit}' pubspec.lock)"
echo "sqlite3 (pubspec.lock): $SQLITE3_VERSION"

URL="https://github.com/simolus3/sqlite3.dart/releases/download/sqlite3-${SQLITE3_VERSION}/sqlite3.wasm"
curl -fsSL -o web/sqlite3.wasm "$URL"

# Verify against the digest GitHub publishes for the release asset.
EXPECTED="$(curl -fsSL "https://api.github.com/repos/simolus3/sqlite3.dart/releases/tags/sqlite3-${SQLITE3_VERSION}" \
  | python3 -c "import json,sys; d=json.load(sys.stdin); print(next(a['digest'].removeprefix('sha256:') for a in d['assets'] if a['name']=='sqlite3.wasm'))")"
ACTUAL="$(sha256sum web/sqlite3.wasm | cut -d' ' -f1)"
if [ "$EXPECTED" != "$ACTUAL" ]; then
  echo "ERROR: sqlite3.wasm sha256 mismatch" >&2
  echo "  expected: $EXPECTED" >&2
  echo "  actual:   $ACTUAL" >&2
  exit 1
fi
echo "web/sqlite3.wasm sha256 verified: $ACTUAL"

DART="${DART:-dart}"
"$DART" compile js -O2 -o web/drift_worker.js tool/drift_worker.dart
# dart compile js also emits .deps/.map sidecars; only the worker
# itself is vendored.
rm -f web/drift_worker.js.deps web/drift_worker.js.map
echo "web/drift_worker.js compiled ($(stat -c%s web/drift_worker.js) bytes)"
