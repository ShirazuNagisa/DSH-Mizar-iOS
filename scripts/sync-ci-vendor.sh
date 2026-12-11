#!/bin/bash
#
# Mirror the fixture host into ci_scripts/vendor.
#
# Why a copy exists at all: Xcode Cloud runs a test action in two phases, and the
# second one (`test-without-building`) has no source checkout -- only `ci_scripts`
# survives. The UI suite talks to `scripts/mock-host.mjs` on localhost, so the
# host has to travel inside that directory, together with its one dependency and
# the port table, or every UI test times out there.
#
# The copy is checked, not trusted: `--check` fails when the vendored files differ
# from their sources, and `ci_scripts/ci_pre_xcodebuild.sh` fails the build in the
# first phase when they drift. Run this after changing mock-host.mjs, its ports or
# the `ws` version:
#
#   scripts/sync-ci-vendor.sh            # refresh the copies
#   scripts/sync-ci-vendor.sh --check    # verify (also runs inside pre-merge)
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VENDOR="$ROOT/ci_scripts/vendor"
PORTS_FILE="$ROOT/DSH-MizarUITests/MockPorts.swift"

CHECK=0
[ "${1:-}" = "--check" ] && CHECK=1

failures=0
note() {
  if [ "$CHECK" = "1" ]; then
    echo "sync-ci-vendor: $1" >&2
    failures=$((failures + 1))
  else
    echo "sync-ci-vendor: $1"
  fi
}

for pair in "scripts/mock-host.mjs:$VENDOR/scripts/mock-host.mjs"; do
  src="${pair%%:*}"
  dst="${pair##*:}"
  if [ "$CHECK" = "1" ]; then
    if ! cmp -s "$ROOT/$src" "$dst"; then
      note "$src differs from ci_scripts/vendor/${dst#$VENDOR/} (run scripts/sync-ci-vendor.sh)"
    fi
  else
    mkdir -p "$(dirname "$dst")"
    cp "$ROOT/$src" "$dst"
    echo "sync-ci-vendor: $src -> ${dst#$ROOT/}"
  fi
done

# `ws` is the only dependency the host imports (`../node_modules/ws/index.js`
# relative to the vendored script, which is why the tree keeps that layout).
# package.json is deliberately left out: node resolves the file directly, and
# its "version" field would read as an accidental version bump to the
# workspace's pre-commit check.
if [ "$CHECK" = "1" ]; then
  if [ ! -f "$VENDOR/node_modules/ws/index.js" ]; then
    note "ci_scripts/vendor/node_modules/ws is missing or empty (run scripts/sync-ci-vendor.sh)"
  elif [ -d "$ROOT/node_modules/ws" ]; then
    if ! diff -r -x package.json "$ROOT/node_modules/ws" "$VENDOR/node_modules/ws" >/dev/null 2>&1; then
      note "node_modules/ws differs from ci_scripts/vendor/node_modules/ws (run scripts/sync-ci-vendor.sh)"
    fi
  else
    # A fresh clone has no node_modules; the vendored copy is the only one and
    # there is nothing to compare it with until somebody runs npm install.
    echo "sync-ci-vendor: no node_modules/ws in the checkout; vendored copy present, comparison skipped"
  fi
else
  rm -rf "$VENDOR/node_modules/ws"
  mkdir -p "$VENDOR/node_modules/ws"
  (
    cd "$ROOT/node_modules/ws"
    find . -type f ! -name package.json -print | while IFS= read -r file; do
      mkdir -p "$VENDOR/node_modules/ws/$(dirname "$file")"
      cp "$file" "$VENDOR/node_modules/ws/$file"
    done
  )
  echo "sync-ci-vendor: node_modules/ws (js only) -> ci_scripts/vendor/node_modules/ws"
fi

# The port table is the `// mock-ports:` line, the single source of truth that
# scripts/ios.sh and scripts/mock-hosts.sh already read.
line="$(grep -m1 '// mock-ports:' "$PORTS_FILE" || true)"
if [ -z "$line" ]; then
  echo "sync-ci-vendor: no '// mock-ports:' line in DSH-MizarUITests/MockPorts.swift" >&2
  exit 1
fi
wanted="$(printf '%s\n' "${line#// mock-ports:}" | tr -s ' \t' '\n' | sed '/^$/d')"
# Interim pair, mirrored from scripts/ios.sh: AccountUITests still reads 19395
# and the AppFlow second machine pairs on 19396.
wanted="$(printf '%s\n19395\n19396\n' "$wanted")"
if [ "$CHECK" = "1" ]; then
  [ -f "$VENDOR/mock-ports.txt" ] || note "ci_scripts/vendor/mock-ports.txt is missing"
  if [ -f "$VENDOR/mock-ports.txt" ] && [ "$wanted" != "$(cat "$VENDOR/mock-ports.txt")" ]; then
    note "mock-ports.txt does not match MockPorts.swift (run scripts/sync-ci-vendor.sh)"
  fi
else
  printf '%s\n' "$wanted" >"$VENDOR/mock-ports.txt"
  echo "sync-ci-vendor: wrote ci_scripts/vendor/mock-ports.txt"
fi

if [ "$CHECK" = "1" ] && [ "$failures" -ne 0 ]; then
  echo "sync-ci-vendor: $failures problem(s); the cloud UI lane would run a stale fixture host" >&2
  exit 1
fi
