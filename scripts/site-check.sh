#!/usr/bin/env bash
# Checks the website's paths, statuses and headers.
#
#   scripts/site-check.sh          serve site/ locally with wrangler dev (port 8790) and check it
#   scripts/site-check.sh --live   check https://getripcord.app and the www redirect
#
# The local server is stopped at the end, also when a check fails.
set -euo pipefail

live=0
case "${1:-}" in
  "") ;;
  --live) live=1 ;;
  *) echo "usage: scripts/site-check.sh [--live]" >&2; exit 2 ;;
esac
if [[ $# -gt 1 ]]; then echo "usage: scripts/site-check.sh [--live]" >&2; exit 2; fi

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
work=$(mktemp -d)
server_pid=""
failures=0

# Stops a process and everything it started (npx, wrangler, workerd).
stop_tree() {
  local pid=$1 child
  for child in $(pgrep -P "$pid" 2>/dev/null || true); do stop_tree "$child"; done
  kill "$pid" 2>/dev/null || true
}

cleanup() {
  if [[ -n "$server_pid" ]]; then stop_tree "$server_pid"; wait "$server_pid" 2>/dev/null || true; fi
  rm -rf -- "${work:?}"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }
pass() { echo "ok:   $*"; }

if ((live)); then
  base="https://getripcord.app"
else
  base="http://127.0.0.1:8790"
  command -v npx >/dev/null 2>&1 || { echo "npx is not on PATH" >&2; exit 1; }
  if curl -s -o /dev/null --max-time 2 "$base/"; then echo "port 8790 is already in use" >&2; exit 1; fi
  export WRANGLER_SEND_METRICS=false
  (cd "$root/worker" && exec npx wrangler dev --config ../site/wrangler.jsonc --port 8790 --ip 127.0.0.1) >"$work/wrangler.log" 2>&1 &
  server_pid=$!
  ready=0
  for _ in $(seq 1 90); do
    if curl -s -o /dev/null --max-time 2 "$base/"; then ready=1; break; fi
    kill -0 "$server_pid" 2>/dev/null || break
    sleep 1
  done
  if ((!ready)); then
    echo "wrangler dev did not start; its log:" >&2
    cat "$work/wrangler.log" >&2
    exit 1
  fi
fi

# fetch <path-or-url>: writes headers to $work/h and the body to $work/b, prints the status.
fetch() {
  local url=$1
  [[ $url == /* ]] && url="$base$url"
  curl -sS --max-time 20 -o "$work/b" -D "$work/h" -w '%{http_code}' "$url"
}
header() { tr -d '\r' <"$work/h" | grep -i "^$1:" | head -n 1 | sed 's/^[^:]*: *//' || true; }

expect_status() {
  local path=$1 want=$2 got
  got=$(fetch "$path") || { fail "$path: request failed"; return; }
  if [[ $got == "$want" ]]; then pass "$path answers $want"; else fail "$path answers $got, wanted $want"; fi
}

for p in / /install /privacy /security /support; do expect_status "$p" 200; done

expect_status /.well-known/security.txt 200
if [[ $(header content-type) == text/plain* ]]; then pass "security.txt is text/plain"; else fail "security.txt content-type is '$(header content-type)'"; fi

expect_status /no-such-page 404
if grep -q '<h1[^>]*>Page not found</h1>' "$work/b"; then pass "the 404 page is served"; else fail "the 404 answer is not the 404 page"; fi

expect_status / 200
if [[ -n $(header content-security-policy) ]]; then pass "/ carries content-security-policy"; else fail "/ has no content-security-policy"; fi
if [[ $(header x-content-type-options) == nosniff ]]; then pass "/ carries x-content-type-options: nosniff"; else fail "/ has no x-content-type-options: nosniff"; fi

if ((live)); then
  if [[ -n $(header strict-transport-security) ]]; then pass "/ carries strict-transport-security"; else fail "/ has no strict-transport-security"; fi
  got=$(fetch "https://www.getripcord.app/support?x=1" 2>/dev/null) || got=000
  if [[ $got == 301 && $(header location) == "https://getripcord.app/support?x=1" ]]; then
    pass "www redirects to the apex with path and query"
  else
    fail "www/support?x=1 answers $got, location '$(header location)'"
  fi
fi

if ((failures)); then echo "$failures check(s) failed" >&2; exit 1; fi
echo "all site checks passed against $base"
