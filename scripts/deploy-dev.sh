#!/usr/bin/env bash
# Deploys the development relay and hub (ripcord-relay-dev, ripcord-hub-dev) to the
# account's workers.dev subdomain, then checks both health endpoints.
#
# Needs, in the environment:
#   RIPCORD_WORKERS_SUBDOMAIN  the account's workers.dev subdomain (kept out of the repository)
#   CLOUDFLARE_ACCOUNT_ID      the Cloudflare account
#   CLOUDFLARE_API_TOKEN       a token that may deploy Workers; never printed
# The relay's APNs key is a secret set separately with `wrangler secret put --env dev`.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
command -v npx >/dev/null 2>&1 || { echo "npx is not on PATH" >&2; exit 1; }
: "${CLOUDFLARE_ACCOUNT_ID:?set CLOUDFLARE_ACCOUNT_ID}"
: "${CLOUDFLARE_API_TOKEN:?set CLOUDFLARE_API_TOKEN}"
sub=${RIPCORD_WORKERS_SUBDOMAIN:-}
if [[ ! $sub =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]]; then
  echo "set RIPCORD_WORKERS_SUBDOMAIN to the account's workers.dev subdomain" >&2
  exit 1
fi

hub="https://ripcord-hub-dev.$sub.workers.dev"
relay="https://ripcord-relay-dev.$sub.workers.dev"
export WRANGLER_SEND_METRICS=false

cd "$root/worker"
npx wrangler deploy --config wrangler.relay.jsonc --env dev
npx wrangler deploy --config wrangler.hub.jsonc --env dev --var "HUB_URL:$hub" --var "RELAY_URL:$relay"

# A fresh workers.dev name can take a few seconds to answer.
check() {
  local url=$1 body
  for _ in 1 2 3 4 5 6; do
    if body=$(curl -fsS --max-time 10 "$url/v1/health" 2>/dev/null); then
      echo "$url/v1/health: $body"
      return 0
    fi
    sleep 5
  done
  echo "$url/v1/health did not answer 200" >&2
  return 1
}
check "$relay"
check "$hub"
