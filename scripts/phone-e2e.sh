#!/usr/bin/env bash
# Builds the ripcord command-line tool, runs the real hub and relay locally, then runs the phone's
# end-to-end tests (ios/RipcordPackage, RipcordE2ETests) against them. Extra arguments go to `swift test`.
# The whole run has a 15-minute limit. When it is reached the running step is stopped and the servers and
# the temporary directory are cleaned up like after any other exit; the status is 124.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib/local-servers.sh
source "$root/scripts/lib/local-servers.sh"

for tool in npx cargo swift curl lsof; do
  command -v "$tool" >/dev/null 2>&1 || { echo "$tool is not on PATH" >&2; exit 1; }
done

state=$(mktemp -d "${TMPDIR:-/tmp}/ripcord-phone-e2e.XXXXXX")
step=0
watchdog=0

cleanup() {
  trap - EXIT TERM INT
  if [ "$watchdog" -gt 0 ]; then
    kill -TERM -- "-$watchdog" 2>/dev/null || true
    wait "$watchdog" 2>/dev/null || true
  fi
  [ "$step" -gt 0 ] && kill -TERM -- "-$step" 2>/dev/null || true
  stop_local_servers "$state"
  rm -rf "$state"
}
trap cleanup EXIT

limit_reached() {
  echo "phone-e2e: the time limit (15 minutes) was reached; stopping" >&2
  exit 124
}
trap limit_reached TERM INT

# Each step runs in its own process group, so the limit (or Ctrl-C) can stop it and everything it started.
set -m
( sleep "${RIPCORD_E2E_LIMIT:-900}"; kill -TERM $$ ) &
watchdog=$!

run() {
  "$@" &
  step=$!
  local status=0
  wait "$step" || status=$?
  step=0
  return "$status"
}

run bash -c 'cd "$1/cli" && cargo build' bash "$root"
start_local_servers "$state"

cd "$root/ios/RipcordPackage"
run env \
  RIPCORD_E2E_HUB="http://127.0.0.1:$local_hub_port" \
  RIPCORD_E2E_RELAY="http://127.0.0.1:$local_relay_port" \
  RIPCORD_CLI="$root/cli/target/debug/ripcord" \
  swift test --filter RipcordE2ETests "$@"
