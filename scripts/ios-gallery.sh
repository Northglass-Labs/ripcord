#!/usr/bin/env bash
# Render every Ripcord screen and state in light, dark and the largest text size, run the accessibility audit on each,
# and export the screenshots to ios/build/gallery/<name>-<light|dark|large>.png. The app is built once, then two
# simulators ("Ripcord QA" and "Ripcord QA 2", made on first use and left on) share the screens. After them the smallest
# iPhone ("Ripcord QA SE") runs LargestTextUITests: large text runs out of room there first, and the audit misses that.
# Usage: scripts/ios-gallery.sh
# When a screen fails, the others are still exported and the exit status is not 0.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/ios/build/gallery"
RAW="$(mktemp -d "${TMPDIR:-/tmp}/ripcord-gallery.XXXXXX")"
trap 'rm -rf "$RAW"' EXIT

"$ROOT/scripts/ios-test.sh" build > "$RAW/build.log" 2>&1 || { tail -n 40 "$RAW/build.log" >&2; exit 1; }
idle() { top -l 2 -s 1 -n 0 | awk '/CPU usage/ { idle = $7 } END { print int(idle) }'; }
# One at a time, and the tests only once the Mac has room again: a simulator that starts for the first time keeps every
# core busy for minutes, and tests on top of that time out. After that it stays on, and there is nothing to wait for.
start() { # <simulator> <device type>
  RIPCORD_SIMULATOR="$1" RIPCORD_SIMULATOR_TYPE="$2" "$ROOT/scripts/ios-test.sh" boot
  for _ in {1..60}; do
    if [[ $(idle) -ge 50 ]]; then break; fi
    sleep 4
  done
}
start "Ripcord QA" iPhone-17-Pro
start "Ripcord QA 2" iPhone-17-Pro

run() { # <number> <simulator> <test class>...
  local number=$1 simulator=$2 only=()
  shift 2
  for class in "$@"; do only+=("-only-testing:RipcordUITests/$class"); done
  RIPCORD_PREBUILT=1 RIPCORD_SIMULATOR="$simulator" RIPCORD_RESULT="$RAW/$number.xcresult" \
    "$ROOT/scripts/ios-test.sh" ui "${only[@]}" > "$RAW/$number.log" 2>&1
}
run 1 "Ripcord QA" GalleryInboxUITests GallerySettingsUITests &
FIRST=$!
run 2 "Ripcord QA 2" GalleryRequestUITests GalleryPairingUITests &
SECOND=$!
STATUS=0
wait "$FIRST" || STATUS=1
wait "$SECOND" || STATUS=1
start "Ripcord QA SE" iPhone-SE-3rd-generation
run 3 "Ripcord QA SE" LargestTextUITests || STATUS=1
grep -hE "error: |Test case .* failed|Test Case .* failed" "$RAW"/[123].log >&2 || true

rm -rf "$OUT"
mkdir -p "$OUT"
for number in 1 2; do
  [[ -d "$RAW/$number.xcresult" ]] || { tail -n 20 "$RAW/$number.log" >&2; continue; }
  xcrun xcresulttool export attachments --path "$RAW/$number.xcresult" --output-path "$RAW/shots-$number" >/dev/null
done
/usr/bin/python3 -I - "$RAW" "$OUT" <<'PY'
import glob, json, os, shutil, sys
raw, out = sys.argv[1:3]
count = 0
for manifest in glob.glob(os.path.join(raw, "shots-*", "manifest.json")):
    for test in json.load(open(manifest)):
        for att in test.get("attachments", []):
            name = att.get("suggestedHumanReadableName", "")
            stem = name.split("_")[0]  # Xcode appends "_<n>_<uuid>" to the attachment name
            if not stem.endswith(("-light", "-dark", "-large")):
                continue
            shutil.copy(os.path.join(os.path.dirname(manifest), att["exportedFileName"]), os.path.join(out, stem + ".png"))
            count += 1
print(f"gallery: {count} screenshots in {out}")
PY
exit "$STATUS"
