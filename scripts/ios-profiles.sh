#!/usr/bin/env bash
# Make (or reuse) and install Ripcord's two App Store provisioning profiles:
#   com.northglass.ripcord                           -> "Ripcord App Store 2026-12"
#   com.northglass.ripcord.notification-service      -> "Ripcord Notification Service App Store 2026-12"
#
# Creating a profile changes the Apple developer account, so the first run needs the
# owner's yes. Look first with --dry-run: it makes only read-only App Store Connect calls
# and prints the request it would send; it creates and installs nothing.
#
# Needs: the "iPhone Distribution" identity in the keychain and the App Store
# Connect API key env file (ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_FILE) that RIPCORD_ASC_ENV
# names. Key material is only ever referenced by path.
#
# Usage: scripts/ios-profiles.sh [--dry-run]
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=scripts/lib/asc.sh
. "$ROOT/scripts/lib/asc.sh"

TEAM_ID="5AZAN5JTXR"
PAIRS=(
  "com.northglass.ripcord|Ripcord App Store 2026-12"
  "com.northglass.ripcord.notification-service|Ripcord Notification Service App Store 2026-12"
)
DEST_DIRS=("$HOME/Library/MobileDevice/Provisioning Profiles" "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles")

DRY=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY=1 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

asc_load_env || exit 1

# The local distribution identities: valid code-signing identities with a private key
# ("iPhone Distribution:" or "Apple Distribution:", this team). Their SHA-1 hashes tie an
# App Store Connect certificate to a key in this keychain; the hashes are never printed.
command -v openssl >/dev/null 2>&1 || { echo "openssl is not on PATH" >&2; exit 1; }
LOCAL_HASHES=$({ security find-identity -v -p codesigning 2>/dev/null || true; } \
  | sed -nE 's/^[[:space:]]*[0-9]+\) ([0-9A-Fa-f]{40}) "((iPhone|Apple) Distribution: [^"]*\('"$TEAM_ID"'\))"[[:space:]]*$/\1/p' \
  | tr 'a-f' 'A-F' || true)
[[ -n $LOCAL_HASHES ]] \
  || { echo "no valid \"iPhone Distribution\" or \"Apple Distribution\" signing identity for team $TEAM_ID (with its private key) in the keychain; nothing to sign with" >&2; exit 1; }

# call METHOD PATH [BODY_FILE]: an asc call whose failure stops the run with Apple's reason.
call() {
  local resp
  if ! resp=$(asc "$@"); then
    echo "App Store Connect refused $1 $2:" >&2
    asc_errors "$resp"
    exit 1
  fi
  printf '%s' "$resp"
}

# The distribution certificate App Store Connect knows that is one of those identities
# (the SHA-1 of its DER content equals the identity's hash) and has not expired.
CERTS=$(call GET "/v1/certificates?filter[certificateType]=IOS_DISTRIBUTION,DISTRIBUTION&limit=200&fields[certificates]=certificateContent,certificateType,expirationDate")
CERT_ID=$(printf '%s' "$CERTS" | LOCAL="$LOCAL_HASHES" jget '
  const mine = new Set(process.env.LOCAL.split("\n").filter(Boolean));
  const sha1 = (b64) => require("crypto").createHash("sha1").update(Buffer.from(String(b64 ?? ""), "base64")).digest("hex").toUpperCase();
  const now = Date.now();
  const hit = (d.data ?? []).find(c => c.attributes?.certificateContent && mine.has(sha1(c.attributes.certificateContent)) && (!c.attributes?.expirationDate || Date.parse(c.attributes.expirationDate) > now));
  hit?.id' 2>/dev/null || true)
if [[ -z $CERT_ID ]]; then
  echo "none of App Store Connect's distribution certificates matches a valid local signing identity (or the match has expired); stopping" >&2
  exit 1
fi
echo "Distribution certificate: $CERT_ID"

install_profile() { # name uuid base64-content bundle-id
  local name=$1 uuid=$2 content=$3 bundle=$4 dir other file got_name got_app
  for dir in "${DEST_DIRS[@]}"; do
    mkdir -p "$dir"
    file="$dir/$uuid.mobileprovision"
    printf '%s' "$content" | base64 -D >"$file"
    chmod 644 "$file"
    got_name=$(security cms -D -i "$file" | plutil -extract Name raw -o - - 2>/dev/null || true)
    got_app=$(security cms -D -i "$file" | plutil -extract Entitlements.application-identifier raw -o - - 2>/dev/null || true)
    if [[ $got_name != "$name" || $got_app != "$TEAM_ID.$bundle" ]]; then
      for other in "${DEST_DIRS[@]}"; do rm -f "$other/$uuid.mobileprovision"; done
      echo "the profile decoded from App Store Connect is \"$got_name\" for \"$got_app\", not \"$name\" for \"$TEAM_ID.$bundle\"; removed it" >&2
      exit 1
    fi
  done
  echo "Installed \"$name\" ($uuid)"
}

for pair in "${PAIRS[@]}"; do
  BUNDLE=${pair%%|*}
  NAME=${pair#*|}
  echo "== $NAME ($BUNDLE)"

  # filter[identifier] also matches longer identifiers, so keep only the exact one.
  IDS=$(call GET "/v1/bundleIds?filter[identifier]=$(urlencode "$BUNDLE")&limit=200&fields[bundleIds]=identifier,platform")
  BUNDLE_RES=$(printf '%s' "$IDS" | BUNDLE="$BUNDLE" jget '(d.data ?? []).find(b => b.attributes?.identifier === process.env.BUNDLE)?.id')
  [[ -n $BUNDLE_RES ]] || { echo "App Store Connect has no bundle ID exactly equal to $BUNDLE" >&2; exit 1; }

  PROFILES=$(call GET "/v1/profiles?filter[name]=$(urlencode "$NAME")&limit=200&fields[profiles]=name,profileState,profileType,uuid,profileContent")
  FOUND=$(printf '%s' "$PROFILES" | NAME="$NAME" jget '
    const p = (d.data ?? []).find(p => p.attributes?.name === process.env.NAME && p.attributes?.profileType === "IOS_APP_STORE");
    p ? p.attributes.profileState : ""')

  case "$FOUND" in
    ACTIVE)
      # The profile must be signed for the local certificate, or Xcode cannot use it.
      PROFILE_ID=$(printf '%s' "$PROFILES" | NAME="$NAME" jget '(d.data ?? []).find(p => p.attributes?.name === process.env.NAME && p.attributes?.profileType === "IOS_APP_STORE").id')
      PROFILE_CERTS=$(call GET "/v1/profiles/$PROFILE_ID/certificates?fields[certificates]=certificateType&limit=200")
      HAS_CERT=$(printf '%s' "$PROFILE_CERTS" | CERT_ID="$CERT_ID" jget '(d.data ?? []).some(c => c.id === process.env.CERT_ID)' || true)
      if [[ $HAS_CERT != true ]]; then
        echo "the profile \"$NAME\" is ACTIVE but is not signed for the local distribution certificate." >&2
        echo "Deleting it and creating it again under the same name is the owner's step; nothing was changed." >&2
        exit 1
      fi
      if [[ $DRY -eq 1 ]]; then
        echo "dry run: an ACTIVE profile of that name exists for the local certificate; would install it. Nothing changed."
        continue
      fi
      UUID_=$(printf '%s' "$PROFILES" | NAME="$NAME" jget '(d.data ?? []).find(p => p.attributes?.name === process.env.NAME && p.attributes?.profileType === "IOS_APP_STORE").attributes.uuid')
      CONTENT=$(printf '%s' "$PROFILES" | NAME="$NAME" jget '(d.data ?? []).find(p => p.attributes?.name === process.env.NAME && p.attributes?.profileType === "IOS_APP_STORE").attributes.profileContent')
      install_profile "$NAME" "$UUID_" "$CONTENT" "$BUNDLE"
      ;;
    "")
      BODY=$("$NODE" -e '
        const [name, bundle, cert] = process.argv.slice(1);
        process.stdout.write(JSON.stringify({ data: { type: "profiles",
          attributes: { name, profileType: "IOS_APP_STORE" },
          relationships: { bundleId: { data: { type: "bundleIds", id: bundle } },
                           certificates: { data: [{ type: "certificates", id: cert }] } } } }));
      ' "$NAME" "$BUNDLE_RES" "$CERT_ID")
      if [[ $DRY -eq 1 ]]; then
        echo "dry run: no such profile; would send POST /v1/profiles with:"
        printf '%s\n' "$BODY"
        echo "Nothing changed."
        continue
      fi
      CREATED=$(printf '%s' "$BODY" | call POST /v1/profiles -)
      UUID_=$(printf '%s' "$CREATED" | jget 'd.data?.attributes?.uuid')
      CONTENT=$(printf '%s' "$CREATED" | jget 'd.data?.attributes?.profileContent')
      [[ -n $UUID_ && -n $CONTENT ]] || { echo "App Store Connect created the profile but its answer carries no content; fetch it again" >&2; exit 1; }
      echo "Created \"$NAME\""
      install_profile "$NAME" "$UUID_" "$CONTENT" "$BUNDLE"
      ;;
    INVALID)
      echo "the profile \"$NAME\" exists but is INVALID (its App ID gained a capability, or its certificate changed)." >&2
      echo "Deleting it and creating it again under the same name is the owner's step; nothing was changed." >&2
      exit 1
      ;;
    *)
      echo "the profile \"$NAME\" is in state $FOUND, which this script does not handle; nothing was changed" >&2
      exit 1
      ;;
  esac
done

if [[ $DRY -eq 1 ]]; then echo "Dry run complete; nothing was created or installed."; else echo "Both profiles are installed."; fi
