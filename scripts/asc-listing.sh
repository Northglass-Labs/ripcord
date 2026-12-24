#!/usr/bin/env bash
# Push Ripcord's App Store listing (docs/app-store/) to App Store Connect.
#
# Usage: scripts/asc-listing.sh [--apply] [--screenshots DIR]
#   (no flags)         read App Store Connect and print what would change; writes nothing
#   --apply            write the localizations, categories, age rating, content rights, the editable
#                      version (renamed to 1.0.0), copyright, release type, review details and price. Every --apply is
#                      the owner's step: it first waits for the owner's signed yes on the phone
#                      (scripts/owner-yes.sh), and a deny, a timeout or an unreachable hub stops it.
#   --screenshots DIR  also replace the two screenshot sets from DIR (1320x2868 and 1206x2622)
#
# Needs the App Store Connect key env file (ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_FILE) that
# RIPCORD_ASC_ENV names, as scripts/ios-release.sh does.
# --apply also needs the review contact in the environment, never in a file:
# RIPCORD_REVIEW_FIRST_NAME, RIPCORD_REVIEW_LAST_NAME and RIPCORD_REVIEW_PHONE (with a +
# country code). Its email is hello@northglass.io.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"
# shellcheck source=scripts/lib/asc.sh
. "$ROOT/scripts/lib/asc.sh"
# shellcheck source=scripts/lib/checkout.sh
. "$ROOT/scripts/lib/checkout.sh"

asc_load_env || exit 1

for arg in "$@"; do
  if [[ $arg == --apply ]]; then
    listing_head=$(git -C "$ROOT" rev-parse HEAD)
    listing_changes=$(git -C "$ROOT" status --porcelain)
    commit=$listing_head
    [[ -z $listing_changes ]] || commit="$listing_head (dirty)"
    "$ROOT/scripts/owner-yes.sh" "push the App Store listing" "App Store Connect" "$commit" || exit 1
    # The wait can be ten minutes. A checkout that moved or changed meanwhile is not what the owner approved.
    if ! checkout_is "$ROOT" "$listing_head" "$listing_changes"; then
      echo "the checkout changed while the owner was asked; nothing was pushed" >&2
      exit 1
    fi
    break
  fi
done

ASC_KEY_ID="$ASC_KEY_ID" ASC_ISSUER_ID="$ASC_ISSUER_ID" ASC_KEY_FILE="$ASC_KEY_FILE" \
  RIPCORD_REVIEW_FIRST_NAME="${RIPCORD_REVIEW_FIRST_NAME:-}" \
  RIPCORD_REVIEW_LAST_NAME="${RIPCORD_REVIEW_LAST_NAME:-}" \
  RIPCORD_REVIEW_PHONE="${RIPCORD_REVIEW_PHONE:-}" \
  "$NODE" "$ROOT/scripts/asc-listing.mjs" "$@"
