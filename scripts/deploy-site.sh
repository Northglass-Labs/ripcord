#!/usr/bin/env bash
# Deploys the website (ripcord-site) to getripcord.app and www.getripcord.app, then checks the
# live site. Owner-approved; it changes the live Cloudflare account.
#
#   scripts/deploy-site.sh             check the pages, deploy, check live
#   scripts/deploy-site.sh --rollback  roll the site back, then check live
#
# www redirects to the main address through a rule of the zone, site/redirect-rule.json. While it
# does, this script leaves the rules alone. When it doesn't, the script reads them first, stops
# if one is not its own, and applies its rule after the deploy. A token that may not do that
# still deploys the pages.
#
# Needs, in the environment:
#   CLOUDFLARE_ACCOUNT_ID  the Cloudflare account
#   CLOUDFLARE_API_TOKEN   a token that may edit Workers Scripts, and the zone's redirect rules
#                          the first time; never printed, not even under `bash -x`
{ set +x; } 2>/dev/null
set -euo pipefail

mode=deploy
case "${1:-}" in
  "") ;;
  --rollback) mode=rollback ;;
  *) echo "usage: scripts/deploy-site.sh [--rollback]" >&2; exit 2 ;;
esac
if [[ $# -gt 1 ]]; then echo "usage: scripts/deploy-site.sh [--rollback]" >&2; exit 2; fi

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
command -v npx >/dev/null 2>&1 || { echo "npx is not on PATH" >&2; exit 1; }
command -v node >/dev/null 2>&1 || { echo "node is not on PATH" >&2; exit 1; }
# Presence checks expand to "x", so a trace never holds a secret. Wrangler reads both from
# the environment itself.
[[ -n ${CLOUDFLARE_ACCOUNT_ID:+x} ]] || { echo "set CLOUDFLARE_ACCOUNT_ID" >&2; exit 1; }
[[ -n ${CLOUDFLARE_API_TOKEN:+x} ]] || { echo "set CLOUDFLARE_API_TOKEN" >&2; exit 1; }
export CLOUDFLARE_ACCOUNT_ID CLOUDFLARE_API_TOKEN
export WRANGLER_SEND_METRICS=false

work=$(mktemp -d)
cleanup() { rm -rf -- "${work:?}"; }
trap cleanup EXIT
api="https://api.cloudflare.com/client/v4"

# cf <method> <path> [body-file]: the response body goes to $work/out; prints the HTTP status.
# The token reaches curl on its standard input, through a here-document: it is in neither
# curl's arguments nor a trace.
cf() {
  local method=$1 path=$2 body=${3:-}
  local args=(-sS --max-time 30 -X "$method" -o "$work/out" -w '%{http_code}' -H 'Content-Type: application/json')
  if [[ -n $body ]]; then args+=(--data-binary "@$body"); fi
  curl "${args[@]}" -K - "$api$path" <<EOF
header = "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}"
EOF
}

if [[ $mode == rollback ]]; then
  (cd "$root/worker" && npx wrangler rollback --config ../site/wrangler.jsonc --message "rollback by deploy-site.sh")
  "$root/scripts/site-check.sh" --live
  exit 0
fi

echo "== checking the generated pages"
node "$root/site/build.mjs" --check

echo "== checking the www redirect"
rules=apply phase=
www=$(curl -sS --max-time 20 -o /dev/null -w '%{http_code} %{redirect_url}' "https://www.getripcord.app/support?x=1") || www=
if [[ $www == "301 https://getripcord.app/support?x=1" ]]; then
  echo "it works; the zone's rules stay as they are"
  rules=keep
else
  # Read the rules before deploying: one that this script does not own stops the run before
  # anything is changed.
  status=$(cf GET "/zones?name=getripcord.app")
  if [[ $status == 200 ]]; then
    zone=$(node -e 'const r=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")).result; process.stdout.write(r&&r[0]?r[0].id:"")' "$work/out")
    [[ -n $zone ]] || { echo "zone getripcord.app not found" >&2; exit 1; }
    phase="/zones/$zone/rulesets/phases/http_request_dynamic_redirect/entrypoint"
    status=$(cf GET "$phase")
  fi
  case "$status" in
    200)
      foreign=$(node -e '
        const r = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).result;
        const other = (r && r.rules || []).filter((x) => x.ref !== "ripcord_www_to_apex");
        process.stdout.write(other.map((x) => x.ref || x.id || x.description || "(unnamed rule)").join(", "));
      ' "$work/out")
      if [[ -n $foreign ]]; then
        echo "the zone has redirect rules this script does not own: $foreign" >&2
        echo "nothing was deployed; add the ripcord_www_to_apex rule by hand" >&2
        exit 1
      fi
      ;;
    404) echo "no redirect rules yet" ;;
    401 | 403) rules=refused ;;
    *) echo "reading the redirect rules answered $status" >&2; exit 1 ;;
  esac
fi

echo "== deploying ripcord-site"
(cd "$root/worker" && npx wrangler deploy --config ../site/wrangler.jsonc)

if [[ $rules == apply ]]; then
  echo "== applying the www redirect rule"
  node -e '
    const fs = require("fs");
    const rule = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
    fs.writeFileSync(process.argv[2], JSON.stringify({ rules: [rule] }));
  ' "$root/site/redirect-rule.json" "$work/ruleset.json"
  status=$(cf PUT "$phase" "$work/ruleset.json")
  [[ $status == 200 ]] || { echo "applying the rule answered $status; the site is deployed without it" >&2; exit 1; }
elif [[ $rules == refused ]]; then
  echo "the pages are deployed. www.getripcord.app does not redirect: it shows the same pages, and this token may not change that." >&2
  echo "Add the rule of site/redirect-rule.json in Cloudflare's dashboard, or let the token edit Single Redirects. The check below names it." >&2
fi

echo "== checking the live site"
"$root/scripts/site-check.sh" --live
