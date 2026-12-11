#!/bin/bash
#
# Xcode Cloud pre-xcodebuild hook.
#
# Only the UI lane needs this: the XCUITest suite talks to fixture hosts
# (scripts/mock-host.mjs) started on the build machine, and locally
# scripts/ios.sh starts them itself. Xcode Cloud calls xcodebuild directly, so
# this script is the only place that can start them.
#
# Two facts about the Xcode Cloud environment shape this script:
#
#   1. The images do not include Node.js. Homebrew is available, `sudo` is not,
#      so Node is installed through Homebrew when it is missing.
#   2. A test action runs in two phases (`build-for-testing`, then
#      `test-without-building`) and Apple states the source checkout is not
#      available in the second phase. So the hosts are started in the first
#      phase from the checkout and only health-checked in the second one.
#      A host that dies between the phases fails the build here instead of
#      turning into twenty-minute test timeouts.
#
# Escape hatch: set MIZAR_UI_MOCK_HOST in the workflow's environment to point
# the suite at hosts running elsewhere (start them with MOCK_HOST=0.0.0.0).
# In that case this script only health-checks that address and starts nothing.
#
# Environment it reads (all optional):
#   MIZAR_CLOUD_MOCKS=1   start the hosts even if the workflow name has no "ui"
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
elif [ "${MIZAR_CLOUD_MOCKS:-0}" != "1" ] && [[ "${CI_WORKFLOW}" != *[Uu][Ii]* ]]; then
  log "workflow '${CI_WORKFLOW}' is not the UI lane, skipping fixture hosts"
  exit 0
fi

REPO="${CI_PRIMARY_REPOSITORY_PATH:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
ACTION="${CI_XCODEBUILD_ACTION:-}"
PHASE="${ACTION:-local}"

log "workflow='${CI_WORKFLOW:-none}' action='${ACTION:-none}' repo='${REPO}'"

# ---- remote host: nothing to start, only prove it answers -----------------
if [ -n "${MIZAR_UI_MOCK_HOST:-}" ]; then
  command -v nc >/dev/null 2>&1 || { log "nc is missing, cannot health-check the remote host"; exit 1; }
  ports_line="$(grep -m1 '// mock-ports:' "$REPO/DSH-MizarUITests/MockPorts.swift" 2>/dev/null || true)"
  if [ -z "$ports_line" ]; then
    log "MIZAR_UI_MOCK_HOST is set but $REPO/DSH-MizarUITests/MockPorts.swift is unreadable; using the known port list"
    ports_line="// mock-ports: 19400 19404 19408 19412"
  fi
  failed=0
  for port in ${ports_line#// mock-ports:} 19395 19396; do
    if nc -z -w 3 "$MIZAR_UI_MOCK_HOST" "$port" 2>/dev/null; then
      log "remote host ${MIZAR_UI_MOCK_HOST}:${port} up"
    else
      log "remote host ${MIZAR_UI_MOCK_HOST}:${port} NOT answering"
      failed=1
    fi
  done
  [ "$failed" -eq 0 ] || { log "a remote fixture host is down; the UI suite would hang"; exit 1; }
  exit 0
fi

# ---- local hosts ----------------------------------------------------------
if [ ! -f "$REPO/scripts/mock-hosts.sh" ]; then
  # Phase 2 in a checkout-less environment: the hosts started in phase 1 must
  # still be up. If they are not, fail loudly rather than at test time.
  if [ "$PHASE" = "test-without-building" ]; then
    log "source checkout is not here (expected in phase 2); health-checking hosts started in phase 1"
    missing=0
    for port in 19395 19396 19400 19404 19408 19412 19416 19420; do
      nc -z 127.0.0.1 "$port" 2>/dev/null || missing=1
    done
    if [ "$missing" -ne 0 ]; then
      log "fixture hosts did not survive into the test phase"
      log "set MIZAR_UI_MOCK_HOST in the workflow environment to run them on another machine"
      exit 1
    fi
    exit 0
  fi
  log "no scripts/mock-hosts.sh under $REPO; is CI_PRIMARY_REPOSITORY_PATH correct?"
  exit 1
fi

if [ ! -d "$REPO/node_modules/ws" ]; then
  if [ ! -f "$REPO/package.json" ]; then
    log "package.json missing; cannot install the fixture host's one dependency"
    exit 1
  fi
  if ! command -v node >/dev/null 2>&1; then
    log "node is not on the image; installing it with Homebrew"
    if ! command -v brew >/dev/null 2>&1; then
      log "Homebrew is missing too; Xcode Cloud images normally ship it, so this is unexpected"
      exit 1
    fi
    brew install node >/tmp/brew-node.log 2>&1 || {
      tail -20 /tmp/brew-node.log >&2
      log "brew install node failed"
      exit 1
    }
    command -v node >/dev/null 2>&1 || {
      log "node is still not on PATH after installing it"
      exit 1
    }
  fi
  log "installing the fixture host dependency (ws)"
  ( cd "$REPO" && npm install --no-audit --no-fund --loglevel=error ) || {
    log "npm install failed"
    exit 1
  }
fi

"$REPO/scripts/mock-hosts.sh" start
"$REPO/scripts/mock-hosts.sh" status
