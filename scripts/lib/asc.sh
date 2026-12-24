# Shared helpers for scripts/ios-profiles.sh and scripts/ios-release.sh: load the App Store
# Connect credentials and make one App Store Connect call. Source it; it runs nothing.
# shellcheck shell=bash

ASC_MJS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)/asc.mjs"

# Node 26 is keg-only under Homebrew; any node with fetch and ES modules works.
# RIPCORD_NODE names the binary when set (the tests' fake node); otherwise this choice stands.
if [[ -n ${RIPCORD_NODE:-} ]]; then
  NODE=$RIPCORD_NODE
elif [[ -x /opt/homebrew/opt/node@26/bin/node ]]; then
  NODE=/opt/homebrew/opt/node@26/bin/node
else
  NODE=$(command -v node || true)
fi

# asc_load_env: read the env file that RIPCORD_ASC_ENV names (ASC_KEY_ID, ASC_ISSUER_ID and
# ASC_KEY_FILE) into plain shell variables, not exported: asc() and xcodebuild
# -exportArchive are handed what they need and nothing else inherits it. The file says
# `export` (and a calling shell may have exported the names already), so `export -n`
# takes the attribute off again once the file is read; the values stay. Nothing is
# printed and no key file is read here.
asc_load_env() {
  local env_file=${RIPCORD_ASC_ENV:-}
  [[ -n $NODE ]] || { echo "node is not on PATH" >&2; return 1; }
  [[ -n $env_file ]] || { echo "set RIPCORD_ASC_ENV to the file with the App Store Connect key's three values (docs/release.md)" >&2; return 1; }
  [[ -f $env_file ]] || { echo "missing App Store Connect env file: $env_file (RIPCORD_ASC_ENV names it)" >&2; return 1; }
  # shellcheck disable=SC1090
  . "$env_file"
  export -n ASC_KEY_ID ASC_ISSUER_ID ASC_KEY_FILE
  ASC_KEY_FILE=${ASC_KEY_FILE:-}
  ASC_KEY_FILE=${ASC_KEY_FILE/#\~\//$HOME/} # a leading ~/ once, before the -f check
  if [[ -z ${ASC_KEY_ID:-} || -z ${ASC_ISSUER_ID:-} || ! -f ${ASC_KEY_FILE:-/nonexistent} ]]; then
    echo "ASC_KEY_ID / ASC_ISSUER_ID / ASC_KEY_FILE not usable in $env_file" >&2
    return 1
  fi
}

# asc METHOD PATH [BODY_FILE|-]: one call; prints {"status", "body"}; fails unless 2xx.
asc() {
  local out rc=0
  out=$(ASC_KEY_ID="$ASC_KEY_ID" ASC_ISSUER_ID="$ASC_ISSUER_ID" ASC_KEY_FILE="$ASC_KEY_FILE" \
    "$NODE" "$ASC_MJS" "$@") || rc=$?
  if [[ -z $out ]]; then
    echo "asc.mjs printed nothing (exit $rc); treating the call as failed" >&2
    return 1
  fi
  printf '%s\n' "$out"
  return "$rc"
}

# jget EXPR [ARG...]: evaluate the JavaScript expression EXPR against the answer on stdin, where
# `r` is {status, body} and `d` is the body. Prints a string as it is, anything else as
# JSON, and nothing for undefined. Fails when stdin is not an answer. EXPR is always a
# literal of these scripts, never data; ARGs reach it as process.argv[2...].
jget() {
  "$NODE" -e '
    let r;
    try { r = JSON.parse(require("fs").readFileSync(0, "utf8")); } catch { process.exit(3); }
    const d = r.body;
    const v = eval(process.argv[1]);
    if (v !== undefined && v !== null) process.stdout.write(typeof v === "string" ? v : JSON.stringify(v));
  ' "$@"
}

# asc_errors ANSWER: say on stderr why a call failed, one "code — detail" line per errors[]
# entry, or the answer itself when it lists none.
asc_errors() {
  local lines
  # shellcheck disable=SC2016
  lines=$(printf '%s' "$1" | jget '(d?.errors ?? []).map(e => `${e.code ?? "?"} — ${e.detail || e.title || ""}`).join("\n")' 2>/dev/null || true)
  if [[ -n $lines ]]; then
    printf '%s\n' "$lines" >&2
  else
    printf '%s\n' "${1:0:600}" >&2
  fi
}

# urlencode VALUE
urlencode() { "$NODE" -e 'process.stdout.write(encodeURIComponent(process.argv[1]))' "$1"; }
