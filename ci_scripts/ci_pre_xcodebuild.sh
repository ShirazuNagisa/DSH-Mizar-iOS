#!/bin/bash
#
# Xcode Cloud pre-xcodebuild hook.
#
# Only the UI lane needs this: the XCUITest suite talks to fixture hosts
# (scripts/mock-host.mjs) on localhost, and locally scripts/ios.sh starts them.
# Xcode Cloud calls xcodebuild directly, so this script is the only place that
# can start them.
#
# What the environment actually does, measured on build #2/#3 (2026-12-11):
#
#   1. The images do not include Node.js. Homebrew is available, `sudo` is not,
#      so Node is installed through Homebrew (about 35 s).
#   2. A test action runs in two phases -- `build-for-testing`, then
#      `test-without-building` -- and they do not share a machine. Phase 2 has
#      no source checkout and none of phase 1's processes: the hosts started in
#      phase 1 were gone, and `/Volumes/workspace/repository` no longer had the
#      repo. Only `ci_scripts/` survives.
#
# That is why the hosts are started in the *second* phase from a copy that lives
# in ci_scripts/vendor (see scripts/sync-ci-vendor.sh): the checkout cannot be
# relied on there. Phase 1 only checks that the copy is in sync.
#
# Escape hatch: set MIZAR_UI_MOCK_HOST in the workflow's environment to point
# the suite at hosts running elsewhere (start them with MOCK_HOST=0.0.0.0).
# In that case this script only health-checks that address and starts nothing.
#
# Environment it reads (all optional):
#   MIZAR_CLOUD_MOCKS=1   treat the workflow as the UI lane even without "ui" in its name
#   MIZAR_UI_MOCK_HOST    remote fixture host; skips local hosts entirely
#   MIZAR_NO_MOCK=1       do nothing

set -euo pipefail

log() { printf 'ci_pre_xcodebuild: %s\n' "$*"; }

# ---- decide whether this workflow needs the hosts -------------------------
#
# Name the UI workflow with "ui" in it (the setup doc uses `ios-ui`). The
# snapshot/unit lane must not pay for 21 Node processes it never talks to.
if [ "${MIZAR_NO_MOCK:-0}" = "1" ]; then
  log "MIZAR_NO_MOCK=1, nothing to do"
  exit 0
fi
if [ -z "${CI_WORKFLOW:-}" ]; then
  log "not running in Xcode Cloud (CI_WORKFLOW unset), treating as the UI lane"
elif [ "${MIZAR_CLOUD_MOCKS:-0}" != "1" ] && ! [[ "${CI_WORKFLOW}" =~ (^|[-_])[Uu][Ii]([-_]|$) ]]; then
  log "workflow '${CI_WORKFLOW}' is not the UI lane, skipping fixture hosts"
  exit 0
fi

REPO="${CI_PRIMARY_REPOSITORY_PATH:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VENDOR="$SCRIPTS_DIR/vendor"
ACTION="${CI_XCODEBUILD_ACTION:-manual}"
PHASE="${ACTION}"

log "workflow='${CI_WORKFLOW:-none}' action='$ACTION' repo='$REPO'"

# ---- remote host: nothing to start, only prove it answers -----------------
if [ -n "${MIZAR_UI_MOCK_HOST:-}" ]; then
  command -v nc >/dev/null 2>&1 || { log "nc is missing, cannot health-check the remote host"; exit 1; }
  ports_file="$VENDOR/mock-ports.txt"
  if [ ! -f "$ports_file" ]; then
    log "MIZAR_UI_MOCK_HOST is set but $ports_file is missing; cannot list the ports"
    exit 1
  fi
  failed=0
  while read -r port; do
    [ -n "$port" ] || continue
    if nc -z -w 3 "$MIZAR_UI_MOCK_HOST" "$port" 2>/dev/null; then
      log "remote host ${MIZAR_UI_MOCK_HOST}:${port} up"
    else
      log "remote host ${MIZAR_UI_MOCK_HOST}:${port} NOT answering"
      failed=1
    fi
  done <"$ports_file"
  [ "$failed" -eq 0 ] || { log "a remote fixture host is down; the UI suite would hang"; exit 1; }
  exit 0
fi

ensure_node() {
  if command -v node >/dev/null 2>&1; then return 0; fi
  log "node is not on the image; installing it with Homebrew"
  if ! command -v brew >/dev/null 2>&1; then
    log "Homebrew is missing too; Xcode Cloud images normally ship it, so this is unexpected"
    return 1
  fi
  brew install node >/tmp/brew-node.log 2>&1 || {
    tail -20 /tmp/brew-node.log >&2
    log "brew install node failed"
    return 1
  }
  export PATH="$(brew --prefix)/bin:$PATH"
  command -v node >/dev/null 2>&1 || { log "node is still not on PATH after installing it"; return 1; }
  log "node $(node --version) installed"
}

start_from_vendor() {
  local ports_file="$VENDOR/mock-ports.txt"
  [ -f "$ports_file" ] || { log "no vendored port table at $ports_file"; return 1; }
  [ -f "$VENDOR/scripts/mock-host.mjs" ] || { log "no vendored host at $VENDOR/scripts/mock-host.mjs"; return 1; }

  local started=0 port pid log_file tries
  while read -r port; do
    [ -n "$port" ] || continue
    if nc -z 127.0.0.1 "$port" 2>/dev/null; then continue; fi
    log_file="/tmp/dsh-mizar-mock-$port.log"
    ( cd "$VENDOR/scripts" && exec node mock-host.mjs "$port" ) >>"$log_file" 2>&1 &
    pid=$!
    disown "$pid" 2>/dev/null || true
    tries=0
    while [ "$tries" -lt 50 ]; do
      nc -z 127.0.0.1 "$port" 2>/dev/null && break
      sleep 0.2
      tries=$((tries + 1))
    done
    if ! nc -z 127.0.0.1 "$port" 2>/dev/null; then
      log "fixture host on $port did not start; last log lines:"
      tail -5 "$log_file" >&2 || true
      return 1
    fi
    started=$((started + 1))
  done <"$ports_file"
  log "$started fixture host(s) started from ci_scripts/vendor"
}

# ---- phase 1 (checkout available) -----------------------------------------
if [ -f "$REPO/scripts/mock-host.mjs" ]; then
  if [ -x "$REPO/scripts/sync-ci-vendor.sh" ]; then
    if ! "$REPO/scripts/sync-ci-vendor.sh" --check; then
      log "ci_scripts/vendor is stale; run scripts/sync-ci-vendor.sh and push"
      exit 1
    fi
    log "ci_scripts/vendor is in sync with scripts/mock-host.mjs"
  fi
  # Phase 1 and phase 2 do not share a machine, so hosts started here would be
  # gone before the tests run. Only a local run (`CI_WORKFLOW` unset) benefits.
  if [ -n "${CI_WORKFLOW:-}" ]; then
    log "phase 1: nothing to start (phase 2 has its own machine)"
    exit 0
  fi
  "$REPO/scripts/mock-hosts.sh" start
  exit 0
fi

# ---- phase 2 (no checkout; only ci_scripts survived) ----------------------
if [ "$PHASE" != "test-without-building" ]; then
  log "no checkout and not the test phase (action='$PHASE'); nothing to do"
  exit 0
fi
log "no checkout (expected in the test phase); starting hosts from ci_scripts/vendor"
ensure_node || exit 1
start_from_vendor || exit 1
