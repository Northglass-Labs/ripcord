# Store-build gates for scripts/ios-release.sh --store. Source it; it runs nothing.
# shellcheck shell=bash

STORE_RELAY_URL="https://relay.getripcord.app"
STORE_HUB_URL="https://hub.getripcord.app"
STORE_PROBE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)/relay-probe.mjs"

# store_release_relay_url PROJECT_YML: the RIPCORD_RELAY_URL of the Release config, read
# from the "configs:" block of the shared settings. Prints nothing when there is none.
store_release_relay_url() {
  awk '
    /^[[:space:]]*Release:[[:space:]]*$/ { in_release = 1; next }
    in_release && /^[[:space:]]*[A-Za-z]+:[[:space:]]*$/ { in_release = 0 }
    in_release && /RIPCORD_RELAY_URL:/ {
      sub(/^[^:]*:[[:space:]]*/, ""); gsub(/"/, ""); print; exit
    }
  ' "$1"
}

# store_check_relay_config PROJECT_YML: stops the run unless Release points at the
# production relay. The store build ignores RIPCORD_WORKERS_SUBDOMAIN and passes no override.
store_check_relay_config() {
  local url
  url=$(store_release_relay_url "$1")
  if [[ $url != "$STORE_RELAY_URL" ]]; then
    echo "the Release RIPCORD_RELAY_URL in $1 is \"$url\", not $STORE_RELAY_URL; a store build must use the production relay" >&2
    return 1
  fi
}

# store_check_health: both production endpoints must answer "ok":true.
store_check_health() {
  local u body
  for u in "$STORE_RELAY_URL" "$STORE_HUB_URL"; do
    if ! body=$(curl -fsS --max-time 10 "$u/v1/health" 2>/dev/null) || ! grep -Eq '"ok"[[:space:]]*:[[:space:]]*true' <<<"$body"; then
      echo "the production relay or hub is not healthy" >&2
      return 1
    fi
  done
}

# store_check_push: the production relay must be able to push. scripts/relay-probe.mjs registers a made-up
# device token, takes a capability and pushes: Apple refuses the made-up token only after accepting the relay's
# APNs key, which the relay answers with 502 apns_rejected. Any other outcome stops the run, 503
# apns_unavailable (no usable key) included. The probe removes its device in every case. NODE comes from
# scripts/lib/asc.sh; there is no fallback.
store_check_push() {
  [[ -n ${NODE:-} ]] || { echo "node is not set; cannot probe the production relay" >&2; return 1; }
  if ! "$NODE" "$STORE_PROBE" "$STORE_RELAY_URL"; then
    echo "the production relay cannot push; nothing was sent to App Store Connect" >&2
    return 1
  fi
}

# store_gates PROJECT_YML: every --store gate, in order, before any App Store Connect call: the Release relay
# URL, both health checks, then the push probe.
store_gates() {
  store_check_relay_config "$1" || return 1
  store_check_health || return 1
  store_check_push || return 1
}

# release_no_group_note STORE BUILD: what a release says when App Store Connect lists no group on the
# build. Only an internal build's export makes it internal-only; a store build's does not.
release_no_group_note() {
  if [[ $1 -eq 1 ]]; then
    echo "No group listed on build $2. A store build is not internal-only: adding it to external testers or submitting it is the owner's step."
  else
    echo "No group listed on build $2; it is internal-only by its export setting."
  fi
}
