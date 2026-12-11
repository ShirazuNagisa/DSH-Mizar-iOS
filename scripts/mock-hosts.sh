#!/usr/bin/env bash
#
# Start or stop the UI suite's fixture hosts without a simulator.
#
# Why this exists next to scripts/ios.sh: locally `ios.sh test` starts the hosts
# and then runs xcodebuild in the same process tree, so its trap can put them
# away. Xcode Cloud does not call ios.sh -- it calls xcodebuild itself -- so the
# cloud lane needs the hosts started by a detached process that survives the
# script that started it, and stopped by nothing (the build environment is
# thrown away when the action ends).
#
# The port list is the `// mock-ports:` line in DSH-MizarUITests/MockPorts.swift,
# the single source of truth that scripts/ios.sh and scripts/record-impact-map.sh
# already read. Do not add ports here; add classes to that table.
#
# Usage:
#   scripts/mock-hosts.sh start    # start every host, detached; fails loudly
#   scripts/mock-hosts.sh status   # exit 0 only if every port is serving
#   scripts/mock-hosts.sh stop     # stop the hosts this script started
#
# Environment:
#   MIZAR_MOCK_LOG_DIR  where logs and pid files live (default /tmp/dsh-mizar-mocks)
#   MIZAR_NO_MOCK=1     do nothing, exit 0 (same knob as scripts/ios.sh)

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOG_DIR="${MIZAR_MOCK_LOG_DIR:-/tmp/dsh-mizar-mocks}"
PORTS_FILE="$ROOT/DSH-MizarUITests/MockPorts.swift"

log_path() { printf '%s/mock-%s.log' "$LOG_DIR" "$1"; }
pid_path() { printf '%s/mock-%s.pid' "$LOG_DIR" "$1"; }

ports() {
  local line
  line="$(grep -m1 '// mock-ports:' "$PORTS_FILE" || true)"
  if [ -z "$line" ]; then
    echo "mock-hosts: no '// mock-ports:' line in DSH-MizarUITests/MockPorts.swift" >&2
    return 1
  fi
  # shellcheck disable=SC2086 # the list is whitespace-separated on purpose
  printf '%s\n' ${line#// mock-ports:}
  # Interim, mirrored from ios.sh: AccountUITests still reads 19395 and the
  # AppFlow second machine pairs on 19396 (mock-host.mjs hard-codes that
  # identity). Both are single-consumer, so they do not break class parallelism.
  printf '19395\n19396\n'
}

serving() {
  nc -z 127.0.0.1 "$1" 2>/dev/null
}

wait_for() {
  local port="$1" tries=0
  while [ "$tries" -lt 50 ]; do
    serving "$port" && return 0
    sleep 0.2
    tries=$((tries + 1))
  done
  return 1
}

start_one() {
  local port="$1"
  if serving "$port"; then
    printf 'up    %s (already serving)\n' "$port"
    return 0
  fi
  # nohup + disown: the whole point is that this survives the script's exit.
  # Xcode Cloud runs ci_pre_xcodebuild.sh as its own process and then starts
  # xcodebuild afterwards.
  ( cd "$ROOT" && exec node scripts/mock-host.mjs "$port" ) \
    >>"$(log_path "$port")" 2>&1 &
  local pid=$!
  printf '%s\n' "$pid" >"$(pid_path "$port")"
  disown "$pid" 2>/dev/null || true
  if wait_for "$port"; then
    printf 'up    %s (pid %s)\n' "$port" "$pid"
    return 0
  fi
  echo "mock-hosts: port $port did not start; last log lines:" >&2
  tail -5 "$(log_path "$port")" >&2 || true
  echo "mock-hosts: from a fresh clone the fixture host needs its one dependency:" >&2
  echo "  cd $ROOT && npm install --no-audit --no-fund" >&2
  return 1
}

cmd_start() {
  if [ "${MIZAR_NO_MOCK:-0}" = "1" ]; then
    echo "mock-hosts: MIZAR_NO_MOCK=1, nothing started"
    return 0
  fi
  command -v node >/dev/null 2>&1 || {
    echo "mock-hosts: node is not installed; the fixture host cannot start" >&2
    return 1
  }
  mkdir -p "$LOG_DIR"
  local port failed=0
  while read -r port; do
    [ -n "$port" ] || continue
    start_one "$port" || failed=1
  done < <(ports)
  if [ "$failed" -ne 0 ]; then
    echo "mock-hosts: at least one host failed to start" >&2
    return 1
  fi
  echo "mock-hosts: all fixture hosts serving"
}

cmd_status() {
  local port down=0
  while read -r port; do
    [ -n "$port" ] || continue
    if serving "$port"; then
      printf 'up    %s\n' "$port"
    else
      printf 'down  %s\n' "$port"
      down=1
    fi
  done < <(ports)
  return "$down"
}

cmd_stop() {
  local port
  while read -r port; do
    [ -n "$port" ] || continue
    local file
    file="$(pid_path "$port")"
    if [ -f "$file" ]; then
      kill "$(cat "$file")" 2>/dev/null || true
      rm -f "$file"
    fi
    pkill -f "mock-host.mjs $port\b" 2>/dev/null || true
  done < <(ports)
  echo "mock-hosts: stopped"
}

case "${1:-start}" in
  start) cmd_start ;;
  status) cmd_status ;;
  stop) cmd_stop ;;
  *)
    echo "usage: scripts/mock-hosts.sh start|status|stop" >&2
    exit 2
    ;;
esac
