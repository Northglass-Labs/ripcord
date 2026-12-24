#!/usr/bin/env bash
# Runs the real hub locally under `wrangler dev`, then the end-to-end tests of
# the ripcord command-line tool against it. Extra arguments go to the test run.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
for tool in npx cargo; do
  command -v "$tool" >/dev/null 2>&1 || { echo "$tool is not on PATH" >&2; exit 1; }
done

port=${RIPCORD_E2E_PORT:-8787}
if curl -sf "http://127.0.0.1:$port/v1/health" >/dev/null 2>&1; then
  echo "port $port is in use" >&2
  exit 1
fi

state=$(mktemp -d "${TMPDIR:-/tmp}/ripcord-e2e.XXXXXX")
cleanup() {
  pkill -f -- "--persist-to $state/do" || true
  rm -rf "$state"
}
trap cleanup EXIT

(
  cd "$root/worker"
  WRANGLER_SEND_METRICS=false npx wrangler dev -c wrangler.hub.jsonc \
    --ip 127.0.0.1 --port "$port" \
    --var "HUB_URL:http://127.0.0.1:$port" \
    --persist-to "$state/do" \
    --show-interactive-dev-session=false > "$state/wrangler.log" 2>&1
) &

up=0
for _ in $(seq 1 60); do
  if curl -sf "http://127.0.0.1:$port/v1/health" >/dev/null 2>&1; then
    up=1
    break
  fi
  sleep 1
done
if [ "$up" -ne 1 ]; then
  echo "the local hub did not start within 60 s; last lines of its log:" >&2
  tail -n 40 "$state/wrangler.log" >&2
  exit 1
fi

cd "$root/cli"
mkdir "$state/tmp"
set +e
TMPDIR="$state/tmp" RIPCORD_E2E_HUB="http://127.0.0.1:$port" \
  cargo test --test e2e -- --ignored "$@"
status=$?
set -e
exit "$status"
