#!/usr/bin/env bash
# Starts the real hub (port 8787) and relay (port 8788) locally under `wrangler dev`.
# Source this file, then call `start_local_servers <state dir>`; `stop_local_servers <state dir>` ends them.
# The relay has no APNs credentials, so its pushes fail with 503; that is expected.

local_hub_port=8787
local_relay_port=8788

start_local_servers() {
  local state=$1 root up
  root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
  for port in "$local_hub_port" "$local_relay_port"; do
    # Any listener counts, not only one that serves /v1/health.
    if lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1; then
      echo "port $port is in use" >&2
      return 1
    fi
  done
  mkdir -p "$state"
  (
    cd "$root/worker"
    WRANGLER_SEND_METRICS=false npx wrangler dev -c wrangler.hub.jsonc \
      --ip 127.0.0.1 --port "$local_hub_port" --inspector-port 9331 \
      --var "HUB_URL:http://127.0.0.1:$local_hub_port" \
      --var "RELAY_URL:http://127.0.0.1:$local_relay_port" \
      --persist-to "$state/hub-do" \
      --show-interactive-dev-session=false > "$state/hub.log" 2>&1
  ) &
  (
    cd "$root/worker"
    WRANGLER_SEND_METRICS=false npx wrangler dev -c wrangler.relay.jsonc \
      --ip 127.0.0.1 --port "$local_relay_port" --inspector-port 9332 \
      --persist-to "$state/relay-do" \
      --show-interactive-dev-session=false > "$state/relay.log" 2>&1
  ) &
  for _ in $(seq 1 60); do
    up=0
    for port in "$local_hub_port" "$local_relay_port"; do
      curl -sf "http://127.0.0.1:$port/v1/health" >/dev/null 2>&1 && up=$((up + 1))
    done
    [ "$up" -eq 2 ] && return 0
    sleep 1
  done
  echo "the local hub and relay did not both start within 60 s; last log lines:" >&2
  tail -n 40 "$state/hub.log" "$state/relay.log" >&2
  return 1
}

stop_local_servers() {
  local state=$1
  pkill -f -- "--persist-to $state/" || true
}
