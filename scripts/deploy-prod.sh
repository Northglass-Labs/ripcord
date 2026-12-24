#!/usr/bin/env bash
# Deploys the production relay and hub (ripcord-relay, ripcord-hub) to their custom
# domains on getripcord.app, then checks both health endpoints. Owner-approved; it changes
# the live Cloudflare account.
#
#   scripts/deploy-prod.sh             deploy the relay, then the hub, then check
#   scripts/deploy-prod.sh --rollback  roll the hub back, then the relay, then check
#   --override-at-terminal             with either: the owner types getripcord.app at the terminal instead of
#                                      approving on the phone, for when the hub is down
#
# After its local checks and before its first call to Cloudflare, it waits for the owner's signed yes on the phone
# (scripts/owner-yes.sh); a deny, a timeout or an unreachable hub stops it.
#
# A deploy refuses a working tree with uncommitted or untracked changes, prints the commit it
# deploys and gives it to both Workers, whose health answers name it from then on. The deploy is
# done only when they do, and scripts/production.mjs compares it with main every day. The yes is
# for that commit: a checkout that moves or changes while the owner is asked deploys nothing. A
# rollback deploys nothing from the tree.
#
# Needs, in the environment:
#   CLOUDFLARE_ACCOUNT_ID  the Cloudflare account
#   CLOUDFLARE_API_TOKEN   a token that may edit Workers Scripts and the zone's Workers
#                          Routes; never printed
# The relay's APNs key is a secret set separately with `wrangler secret put --env production`.
set -euo pipefail

usage() {
  echo "usage: scripts/deploy-prod.sh [--rollback] [--override-at-terminal]" >&2
  exit 2
}
mode=deploy
override=()
for arg in "$@"; do
  case "$arg" in
    --rollback) [[ $mode == deploy ]] || usage; mode=rollback ;;
    --override-at-terminal) [[ ${#override[@]} -eq 0 ]] || usage; override=(--override-at-terminal) ;;
    *) usage ;;
  esac
done

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=scripts/lib/checkout.sh
. "$root/scripts/lib/checkout.sh"
commit=$(git -C "$root" rev-parse HEAD) || { echo "cannot read the working tree's state" >&2; exit 1; }
# The commit both Workers must name afterwards. A rollback goes back to one this script does not know.
expected=""
if [[ $mode == deploy ]]; then
  dirty=$(git -C "$root" status --porcelain) || { echo "cannot read the working tree's state" >&2; exit 1; }
  if [[ -n $dirty ]]; then
    echo "the working tree has uncommitted changes; deploy only committed code:" >&2
    head -n 10 <<<"$dirty" >&2
    exit 1
  fi
  expected=$commit
  echo "deploying commit $commit"
fi
command -v npx >/dev/null 2>&1 || { echo "npx is not on PATH" >&2; exit 1; }
: "${CLOUDFLARE_ACCOUNT_ID:?set CLOUDFLARE_ACCOUNT_ID}"
: "${CLOUDFLARE_API_TOKEN:?set CLOUDFLARE_API_TOKEN}"
export WRANGLER_SEND_METRICS=false

if [[ $mode == deploy ]]; then
  action="deploy the production hub and relay"
else
  action="roll back the production hub and relay"
fi
"$root/scripts/owner-yes.sh" ${override[@]+"${override[@]}"} "$action" getripcord.app "$commit" || exit 1
# The wait can be ten minutes. A deploy whose checkout moved or changed meanwhile is not what the owner approved.
if [[ $mode == deploy ]] && ! checkout_is "$root" "$commit" ""; then
  echo "the checkout changed while the owner was asked; nothing was deployed" >&2
  exit 1
fi

hub="https://hub.getripcord.app"
relay="https://relay.getripcord.app"

cd "$root/worker"

# Each Worker's current version, read-only: the rollback target. A first deploy has none.
for config in wrangler.relay.jsonc wrangler.hub.jsonc; do
  echo "current version for $config:"
  npx wrangler deployments status --config "$config" --env production || echo "(no deployment yet)"
done

# Six tries, five seconds apart, each needing HTTP 200 and "ok":true, and after a deploy the
# commit it deployed: until then the version before may be the one that answers.
check() {
  local url=$1 body
  for _ in 1 2 3 4 5 6; do
    if body=$(curl -fsS --max-time 10 "$url/v1/health" 2>/dev/null) && [[ $body == *'"ok":true'* ]] &&
      [[ -z $expected || $body == *"\"commit\":\"$expected\""* ]]; then
      echo "$url/v1/health: $body"
      return 0
    fi
    sleep 5
  done
  echo "$url/v1/health did not answer 200 with ok:true${expected:+ from the deployed commit}" >&2
  return 1
}

if [[ $mode == rollback ]]; then
  npx wrangler rollback --config wrangler.hub.jsonc --env production --message "rollback by deploy-prod.sh"
  npx wrangler rollback --config wrangler.relay.jsonc --env production --message "rollback by deploy-prod.sh"
else
  npx wrangler deploy --config wrangler.relay.jsonc --env production --var "COMMIT:$commit"
  npx wrangler deploy --config wrangler.hub.jsonc --env production --var "COMMIT:$commit"
fi

check "$relay"
check "$hub"
