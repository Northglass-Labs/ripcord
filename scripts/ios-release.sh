#!/usr/bin/env bash
# Archive Ripcord, check the archive, upload it to App Store Connect and wait until the
# build is processed and in the internal "Owner testing" TestFlight group.
#
# Without --store every build is internal-only (testFlightInternalTestingOnly): it points
# at the development relay and must never reach external testers or the App Store.
# With --store the build points at the production relay (https://relay.getripcord.app,
# the Release RIPCORD_RELAY_URL in ios/project.yml), leaves out testFlightInternalTestingOnly
# and may go to external testers and the App Store. Before any App Store Connect call it checks
# that the Release relay URL is the production one, that the production relay and hub answer
# /v1/health, and that the relay can push: scripts/relay-probe.mjs registers a made-up device
# token, pushes to it and removes it, and only Apple refusing that token (502 apns_rejected)
# proves that Apple accepts the relay's key (see docs/release.md).
# A --store run first waits for the owner's signed yes on the phone (scripts/owner-yes.sh), before
# the health checks and the probe; a deny, a timeout or an unreachable hub stops it, and so does a
# checkout that moved or changed while the owner was asked.
# The first upload is the owner's yes. Without --archive-only this talks to Apple.
#
# Needs: Xcode, xcodegen, the "iPhone Distribution" identity in the keychain, the
# two App Store profiles (scripts/ios-profiles.sh), RIPCORD_WORKERS_SUBDOMAIN (the
# account's workers.dev subdomain, kept out of the repository, as scripts/deploy-dev.sh
# has it) and the App Store Connect API key env file (ASC_KEY_ID, ASC_ISSUER_ID,
# ASC_KEY_FILE) that RIPCORD_ASC_ENV names. Key material is only ever referenced by path.
#
# Usage: scripts/ios-release.sh [--store] [--archive-only] [--no-wait] [--allow-dirty]
#   --store         a store build on the production relay (see above); it ignores
#                   RIPCORD_WORKERS_SUBDOMAIN
#   --archive-only  archive and check, but don't upload; no tag
#   --no-wait       upload, but don't wait for processing (no group step, no tag)
#   --allow-dirty   build from a working tree with uncommitted changes. The default is to
#                   refuse: a build should trace to a commit. With --store it is allowed
#                   only together with --archive-only: an uploaded store build comes from a commit.
#
# Before anything is built the script asks App Store Connect one question (the
# preflight); if the answer is no it prints Apple's "code — detail" lines and stops.
# Each run writes ios/build/release/<n>/source.txt: the commit, then git status
# --porcelain. When App Store Connect reports the build VALID the script tags that commit
# testflight-<n>, locally (the message ends " (dirty)" for a build of uncommitted
# changes). Pushing tags stays the owner's call.
# The jget expressions are JavaScript in single quotes on purpose.
# shellcheck disable=SC2016
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"
ASC_MJS="$ROOT/scripts/asc.mjs"
# shellcheck source=scripts/lib/asc.sh
. "$ROOT/scripts/lib/asc.sh"
# shellcheck source=scripts/lib/store.sh
. "$ROOT/scripts/lib/store.sh"
# shellcheck source=scripts/lib/checkout.sh
. "$ROOT/scripts/lib/checkout.sh"

APP_ID="6839906129"
TEAM_ID="5AZAN5JTXR"
APP_BUNDLE="com.northglass.ripcord"
EXT_BUNDLE="com.northglass.ripcord.notification-service"
APP_PROFILE="Ripcord App Store 2026-12"
EXT_PROFILE="Ripcord Notification Service App Store 2026-12"
GROUP_NAME="Owner testing"
APP_GROUP="group.com.northglass.ripcord"
POLL_SECONDS=30
POLL_TRIES=90 # 45 minutes

WAIT=1
UPLOAD=1
ALLOW_DIRTY=0
STORE=0
for arg in "$@"; do
  case "$arg" in
    --archive-only) UPLOAD=0 ;;
    --no-wait) WAIT=0 ;;
    --allow-dirty) ALLOW_DIRTY=1 ;;
    --store) STORE=1 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done
if [[ $STORE -eq 1 && $ALLOW_DIRTY -eq 1 && $UPLOAD -eq 1 ]]; then
  echo "--store --allow-dirty is only for --archive-only: an uploaded store build must come from a commit" >&2
  exit 2
fi

# A build should trace to a commit.
DIRTY=$(git status --porcelain)
if [[ -n $DIRTY && $ALLOW_DIRTY -eq 0 ]]; then
  echo "the working tree has uncommitted changes; commit them, or pass --allow-dirty:" >&2
  head -n 10 <<<"$DIRTY" >&2
  exit 1
fi

RELAY_OVERRIDE=()
if [[ $STORE -eq 1 ]]; then
  # A store build changes what the App Store may get: the owner's signed yes comes before any
  # call leaves this computer, the health checks and the push probe included.
  if [[ $UPLOAD -eq 1 ]]; then store_action="store build and upload"; else store_action="store build, archive only"; fi
  store_head=$(git rev-parse HEAD)
  store_commit=$store_head
  [[ -z $DIRTY ]] || store_commit="$store_head (dirty)"
  "$ROOT/scripts/owner-yes.sh" "$store_action" "App Store Connect" "$store_commit" || exit 1
  # The wait can be ten minutes. A checkout that moved or changed meanwhile is not what the owner approved.
  if ! checkout_is "$ROOT" "$store_head" "$DIRTY"; then
    echo "the checkout changed while the owner was asked; nothing was built" >&2
    exit 1
  fi
  # A store build: the production relay comes from project.yml, with no override. Every
  # gate (relay config, health, the push probe) runs before any App Store Connect call.
  store_gates "$ROOT/ios/project.yml" || exit 1
  RELAY_URL="$STORE_RELAY_URL"
else
  # The relay is a build setting, never written into the repository (same rule as deploy-dev.sh).
  sub=${RIPCORD_WORKERS_SUBDOMAIN:-}
  if [[ ! $sub =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]]; then
    echo "set RIPCORD_WORKERS_SUBDOMAIN to the account's workers.dev subdomain" >&2
    exit 1
  fi
  RELAY_URL="https://ripcord-relay-dev.$sub.workers.dev"
  RELAY_OVERRIDE=(RIPCORD_RELAY_URL="$RELAY_URL")
fi

asc_load_env || exit 1

# Preflight: one authenticated call before anything is built. A refused key, an
# unaccepted agreement or no network stops the run here, with Apple's reason.
if ! PRE=$(asc GET "/v1/apps/$APP_ID?fields[apps]=name"); then
  echo "App Store Connect refused the preflight:" >&2
  asc_errors "$PRE"
  exit 1
fi

# Next build number: one above the highest build App Store Connect knows (compared as
# numbers), following links.next for at most 20 pages of 200 so every build counts.
LATEST=0
NEXT="/v1/builds?filter[app]=$APP_ID&limit=200&fields[builds]=version"
for _ in $(seq 1 20); do
  if ! RESP=$(asc GET "$NEXT"); then
    echo "App Store Connect refused the build number lookup:" >&2
    asc_errors "$RESP"
    exit 1
  fi
  PAGE_MAX=$(printf '%s' "$RESP" | jget '
    const v = (d.data ?? []).map(b => b.attributes?.version).filter(x => /^[0-9]+$/.test(String(x))).map(Number);
    v.length ? Math.max(...v) : 0') || PAGE_MAX=""
  [[ $PAGE_MAX =~ ^[0-9]+$ ]] || { echo "could not read the build numbers from App Store Connect" >&2; exit 1; }
  (( PAGE_MAX > LATEST )) && LATEST=$PAGE_MAX
  NEXT=$(printf '%s' "$RESP" | jget 'd.links?.next' || true)
  [[ -n $NEXT ]] || break
done
[[ -z $NEXT ]] || { echo "App Store Connect lists more than 20 pages of builds; cannot be sure of the highest build number" >&2; exit 1; }
BUILD=$((LATEST + 1))

# Both profiles must be installed (a name match in a decoded .mobileprovision).
profile_installed() {
  local f
  for f in "$HOME/Library/MobileDevice/Provisioning Profiles"/*.mobileprovision; do
    [[ -f $f ]] || continue
    [[ $(security cms -D -i "$f" 2>/dev/null | plutil -extract Name raw -o - - 2>/dev/null || true) == "$1" ]] && return 0
  done
  return 1
}
for name in "$APP_PROFILE" "$EXT_PROFILE"; do
  profile_installed "$name" || { echo "the provisioning profile \"$name\" is not installed; run scripts/ios-profiles.sh first" >&2; exit 1; }
done

VERSION=$(grep -m1 'MARKETING_VERSION' ios/project.yml | sed -E 's/.*"([^"]+)".*/\1/')
KIND="internal TestFlight build (development relay)"
[[ $STORE -eq 0 ]] || KIND="store build (production relay)"
echo "Releasing Ripcord $VERSION ($BUILD), $KIND, relay $RELAY_URL"

OUT="$ROOT/ios/build/release/$BUILD"
ARCHIVE="$OUT/Ripcord.xcarchive"
mkdir -p "$OUT"
SOURCE_SHA=$(git rev-parse HEAD)
SOURCE_SHORT=$(git rev-parse --short HEAD)
{ echo "$SOURCE_SHA"; [[ -z $DIRTY ]] || echo "$DIRTY"; } >"$OUT/source.txt"
echo "Source: $SOURCE_SHORT${DIRTY:+ (dirty)}"

# The privacy manifests must match the code before anything is built.
"$NODE" "$ROOT/scripts/privacy-manifests.mjs" || { echo "the privacy manifests do not match the code; fix them, then run again" >&2; exit 1; }

(cd ios && xcodegen generate --quiet)
xcodebuild archive \
  -project ios/Ripcord.xcodeproj -scheme Ripcord -configuration Release \
  -destination "generic/platform=iOS" -archivePath "$ARCHIVE" \
  -derivedDataPath "$ROOT/ios/build/DerivedData-release" \
  CURRENT_PROJECT_VERSION="$BUILD" ${RELAY_OVERRIDE[@]+"${RELAY_OVERRIDE[@]}"} >"$OUT/archive.log" 2>&1 \
  || { tail -40 "$OUT/archive.log"; echo "archive failed (log: $OUT/archive.log)" >&2; exit 1; }
echo "Archived: $ARCHIVE"

# Check the archive before anything leaves the Mac.
APP="$ARCHIVE/Products/Applications/Ripcord.app"
EXT="$APP/PlugIns/RipcordNotificationService.appex"
pb() { /usr/libexec/PlistBuddy -c "Print :$2" "$1" 2>/dev/null; } # file key
fail=0
bad() { echo "archive check failed: $*" >&2; fail=1; }
for bundle in "$APP" "$EXT"; do
  [[ -d $bundle ]] || { bad "missing $bundle"; continue; }
  [[ $(pb "$bundle/Info.plist" RipcordRelayURL || true) == "$RELAY_URL" ]] || bad "$(basename "$bundle"): RipcordRelayURL is not $RELAY_URL"
  [[ $(pb "$bundle/Info.plist" RipcordApnsEnvironment || true) == production ]] || bad "$(basename "$bundle"): RipcordApnsEnvironment is not production"
done
[[ -n $(pb "$APP/Info.plist" NSFaceIDUsageDescription || true) ]] || bad "the app's NSFaceIDUsageDescription is empty or missing"
ENT=$(mktemp)
trap 'rm -f "$ENT"' EXIT
for bundle in "$APP" "$EXT"; do
  [[ -d $bundle ]] || continue
  if ! codesign -d --entitlements :- "$bundle" >"$ENT" 2>/dev/null || [[ ! -s $ENT ]]; then
    bad "$(basename "$bundle"): no signed entitlements"
    continue
  fi
  pb "$ENT" "com.apple.security.application-groups" | grep -qx "[[:space:]]*$APP_GROUP" || bad "$(basename "$bundle"): signed entitlements lack $APP_GROUP"
  [[ $(pb "$ENT" com.apple.developer.usernotifications.time-sensitive || true) == true ]] || bad "$(basename "$bundle"): signed entitlements lack Time Sensitive Notifications"
  if [[ $bundle == "$APP" ]]; then
    [[ $(pb "$ENT" aps-environment || true) == production ]] || bad "the app's signed aps-environment is not production"
  fi
done
# Fixture scenarios are Debug-only; their marker string must not be in the shipped binary.
if [[ -f $APP/Ripcord ]]; then
  [[ $(strings -a "$APP/Ripcord" | grep -c "ripcord-fixture-build" || true) -eq 0 ]] || bad "the app binary contains fixture code (ripcord-fixture-build)"
else
  bad "missing $APP/Ripcord"
fi
# Privacy manifests: the app and every extension under PlugIns/ hold one that parses and does not track.
# Walking PlugIns/ means an extension added later cannot ship without a manifest.
EXT_COUNT=0
manifest_ok() { # bundle
  local m="$1/PrivacyInfo.xcprivacy"
  [[ -f $m ]] || { bad "$(basename "$1"): no PrivacyInfo.xcprivacy"; return; }
  plutil -lint "$m" >/dev/null 2>&1 || { bad "$(basename "$1"): PrivacyInfo.xcprivacy is not a valid property list"; return; }
  [[ $(pb "$m" NSPrivacyTracking || true) == false ]] || bad "$(basename "$1"): NSPrivacyTracking is not false"
}
if [[ -d $APP ]]; then
  manifest_ok "$APP"
  for appex in "$APP"/PlugIns/*.appex; do
    [[ -d $appex ]] || continue
    EXT_COUNT=$((EXT_COUNT + 1))
    manifest_ok "$appex"
  done
fi
[[ $fail -eq 0 ]] || { echo "Nothing was uploaded." >&2; exit 1; }
echo "Archive checks passed: relay URL and APNs environment in both Info.plists, Face ID text, no fixture code, aps-environment production, $APP_GROUP signed in both, privacy manifests in the app and $EXT_COUNT extensions."
if ! pb "$APP/Info.plist" ITSAppUsesNonExemptEncryption >/dev/null; then
  echo "Note: ITSAppUsesNonExemptEncryption is not set, so App Store Connect will ask the export-compliance question for this build. The answer is the owner's; this script never sets it."
fi

if [[ $UPLOAD -eq 0 ]]; then
  echo "Archive only: build $BUILD was not uploaded. Run without --archive-only to ship it (the owner's yes for the first upload)."
  exit 0
fi

# Only a development-relay build is marked internal-only; a store build may go further.
INTERNAL_ONLY_KEY="  <key>testFlightInternalTestingOnly</key><true/>"
[[ $STORE -eq 0 ]] || INTERNAL_ONLY_KEY=""
cat >"$OUT/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>$TEAM_ID</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>iPhone Distribution</string>
  <key>provisioningProfiles</key>
  <dict>
    <key>$APP_BUNDLE</key><string>$APP_PROFILE</string>
    <key>$EXT_BUNDLE</key><string>$EXT_PROFILE</string>
  </dict>
  <key>uploadSymbols</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
$INTERNAL_ONLY_KEY
</dict>
</plist>
PLIST

xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$OUT/ExportOptions.plist" \
  -exportPath "$OUT/export" \
  -authenticationKeyPath "$ASC_KEY_FILE" -authenticationKeyID "$ASC_KEY_ID" \
  -authenticationKeyIssuerID "$ASC_ISSUER_ID" >"$OUT/upload.log" 2>&1 \
  || { tail -40 "$OUT/upload.log"; echo "upload failed (log: $OUT/upload.log)" >&2; exit 1; }
grep -E "Upload succeeded|EXPORT SUCCEEDED|Uploaded" "$OUT/upload.log" | tail -3 || true
echo "Uploaded build $BUILD to App Store Connect."

# The state of build $BUILD as "<processingState> <id>": NOT_YET_VISIBLE until App Store
# Connect lists it. A poll that fails says why on stderr and answers UNKNOWN, so one bad poll
# does not end a wait the upload has already paid for.
build_state() {
  local resp
  if ! resp=$(asc GET "/v1/builds?filter[app]=$APP_ID&filter[version]=$BUILD&fields[builds]=processingState,version"); then
    asc_errors "$resp"
    echo "UNKNOWN -"
    return 0
  fi
  printf '%s' "$resp" | jget '
    const b = (d.data ?? []).find(b => String(b.attributes?.version) === process.argv[2]);
    b ? `${b.attributes.processingState} ${b.id}` : "NOT_YET_VISIBLE -"' "$BUILD" 2>/dev/null || echo "UNKNOWN -"
}

[[ $WAIT -eq 1 ]] || { echo "Not waiting (--no-wait): the Owner testing step and the tag were skipped."; exit 0; }
echo "Waiting for App Store Connect to process build ${BUILD}..."
STATE=UNKNOWN
BUILD_ID=""
for _ in $(seq 1 "$POLL_TRIES"); do
  read -r STATE BUILD_ID <<<"$(build_state)"
  echo "  $(date +%H:%M:%S) $STATE"
  case "$STATE" in
    VALID) break ;;
    INVALID|FAILED) echo "App Store Connect rejected build $BUILD ($STATE)." >&2; exit 1 ;;
  esac
  sleep "$POLL_SECONDS"
done
[[ $STATE == VALID ]] || { echo "Build $BUILD was not VALID after 45 minutes (last state: $STATE); check App Store Connect." >&2; exit 3; }

# The internal group: find it, or create it as an internal group.
if ! GROUPS_RESP=$(asc GET "/v1/betaGroups?filter[app]=$APP_ID&limit=200&fields[betaGroups]=name,isInternalGroup,hasAccessToAllBuilds"); then
  echo "App Store Connect refused the beta group lookup:" >&2
  asc_errors "$GROUPS_RESP"
  exit 1
fi
GROUP=$(printf '%s' "$GROUPS_RESP" | GROUP_NAME="$GROUP_NAME" jget '
  const g = (d.data ?? []).find(g => g.attributes?.name === process.env.GROUP_NAME);
  g ? `${g.id} ${g.attributes.isInternalGroup === true ? "internal" : "EXTERNAL"} ${g.attributes.hasAccessToAllBuilds === true ? "all" : "some"}` : ""')
if [[ -z $GROUP ]]; then
  BODY=$("$NODE" -e '
    process.stdout.write(JSON.stringify({ data: { type: "betaGroups",
      attributes: { name: process.argv[1], isInternalGroup: true, hasAccessToAllBuilds: true },
      relationships: { app: { data: { type: "apps", id: process.argv[2] } } } } }));
  ' "$GROUP_NAME" "$APP_ID")
  if ! CREATED=$(printf '%s' "$BODY" | asc POST /v1/betaGroups -); then
    echo "App Store Connect refused to create the internal group \"$GROUP_NAME\":" >&2
    asc_errors "$CREATED"
    exit 1
  fi
  GROUP="$(printf '%s' "$CREATED" | jget 'd.data?.id') internal all"
  echo "Created the internal group \"$GROUP_NAME\" (the owner adds members)."
fi
read -r GROUP_ID GROUP_KIND GROUP_ACCESS <<<"$GROUP"
[[ $GROUP_KIND == internal ]] || { echo "the beta group \"$GROUP_NAME\" is not an internal group; not adding the build" >&2; exit 1; }
if [[ $GROUP_ACCESS != all ]]; then
  ADD=$(printf '{"data":[{"type":"builds","id":"%s"}]}' "$BUILD_ID" | asc POST "/v1/betaGroups/$GROUP_ID/relationships/builds" - || true)
  ADD_STATUS=$(printf '%s' "$ADD" | jget 'r.status' || true)
  case "$ADD_STATUS" in
    200|201|204) echo "Added build $BUILD to \"$GROUP_NAME\"." ;;
    409) echo "App Store Connect says the build is already in \"$GROUP_NAME\" (or cannot be added); the read-back decides." >&2 ;;
    *) echo "could not add build $BUILD to \"$GROUP_NAME\":" >&2; asc_errors "$ADD"; exit 1 ;;
  esac
fi

# Read back: every group the build is in must be internal.
if ! BUILD_GROUPS=$(asc GET "/v1/builds/$BUILD_ID?include=betaGroups&fields[betaGroups]=name,isInternalGroup"); then
  echo "App Store Connect refused the read-back of the build's groups:" >&2
  asc_errors "$BUILD_GROUPS"
  exit 1
fi
EXTERNAL=$(printf '%s' "$BUILD_GROUPS" | jget '(d.included ?? []).filter(i => i.type === "betaGroups" && i.attributes?.isInternalGroup !== true).map(i => i.attributes?.name).join(", ")')
if [[ -n $EXTERNAL ]]; then
  echo "WARNING: build $BUILD is in a group that is not internal: $EXTERNAL. Remove it there before anyone installs it." >&2
  exit 1
fi
IN_GROUPS=$(printf '%s' "$BUILD_GROUPS" | jget '(d.included ?? []).filter(i => i.type === "betaGroups").map(i => i.attributes?.name).join(", ")')
if [[ -n $IN_GROUPS ]]; then
  echo "Build $BUILD is in these groups, all internal: $IN_GROUPS"
else
  release_no_group_note "$STORE" "$BUILD"
fi

# The tag points at the commit; the message says what else went into the build.
if git tag -a "testflight-$BUILD" -m "TestFlight build $BUILD${DIRTY:+ (dirty)}" "$SOURCE_SHA"; then
  echo "Tagged $SOURCE_SHORT as testflight-$BUILD (local: push tags yourself)."
  [[ -z $DIRTY ]] || echo "That build had uncommitted changes; $OUT/source.txt lists them."
else
  echo "tag testflight-$BUILD was not created (git says why above)" >&2
fi

echo
if [[ $STORE -eq 1 ]]; then
  echo "Build $BUILD is processed: $KIND, in the internal group only. Adding it to external testers or submitting it to the App Store is the owner's step. The owner's steps:"
else
  echo "Build $BUILD is processed and internal-only. The owner's steps:"
fi
if ! pb "$APP/Info.plist" ITSAppUsesNonExemptEncryption >/dev/null; then
  echo "  1. Answer the export-compliance question for build $BUILD in App Store Connect -> TestFlight."
fi
echo "  - Make sure the owner's Apple ID is a member of the \"$GROUP_NAME\" group (TestFlight -> Internal Testing)."
echo "  - Install Ripcord from the TestFlight app on the iPhone."
