#!/usr/bin/env bash
# Make the App Store screenshots from the app's fixtures: StoreScreenshotUITests on "Ripcord QA" (iPhone 17 Pro,
# 1206x2622) and "Ripcord QA Max" (iPhone 17 Pro Max, 1320x2868), each with a clean status bar, exported as JPEG
# without alpha to ios/build/store-screenshots/<width>x<height>/<n>-<name>.jpg.
# Usage: scripts/ios-store-screenshots.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/ios/build/store-screenshots"
RAW="$(mktemp -d "${TMPDIR:-/tmp}/ripcord-store-shots.XXXXXX")"
trap 'rm -rf "$RAW"' EXIT

run_on() { # <simulator name> <device type> <index>
  local name=$1 type=$2 idx=$3
  RIPCORD_SIMULATOR="$name" RIPCORD_SIMULATOR_TYPE="$type" RIPCORD_STATUS_BAR=clean \
    "$ROOT/scripts/ios-test.sh" ui -only-testing:RipcordUITests/StoreScreenshotUITests
  local result
  result=$(ls -td "$ROOT"/ios/build/test-results/ui-*.xcresult | head -n 1)
  mkdir -p "$RAW/$idx"
  xcrun xcresulttool export attachments --path "$result" --output-path "$RAW/$idx" >/dev/null
}

rm -rf "$OUT"
mkdir -p "$OUT"
run_on "Ripcord QA" iPhone-17-Pro 1
run_on "Ripcord QA Max" iPhone-17-Pro-Max 2

/usr/bin/python3 -I - "$RAW" "$OUT" <<'PY'
import json, os, subprocess, sys
raw, out = sys.argv[1:3]
sizes = {}
for idx in sorted(os.listdir(raw)):
    manifest = json.load(open(os.path.join(raw, idx, "manifest.json")))
    for test in manifest:
        for att in test.get("attachments", []):
            stem = att.get("suggestedHumanReadableName", "").split("_")[0]  # Xcode appends "_<n>_<uuid>"
            if not stem.startswith("store-"):
                continue
            src = os.path.join(raw, idx, att["exportedFileName"])
            info = subprocess.run(["sips", "-g", "pixelWidth", "-g", "pixelHeight", src], capture_output=True, text=True, check=True).stdout
            w = int(info.split("pixelWidth:")[1].split()[0]); h = int(info.split("pixelHeight:")[1].split()[0])
            folder = os.path.join(out, f"{w}x{h}")
            os.makedirs(folder, exist_ok=True)
            dest = os.path.join(folder, stem[len("store-"):] + ".jpg")
            subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "best", src, "--out", dest],
                           capture_output=True, check=True)
            sizes[f"{w}x{h}"] = sizes.get(f"{w}x{h}", 0) + 1
expected = ["1206x2622", "1320x2868"]
problems = []
for size in expected:
    folder = os.path.join(out, size)
    files = sorted(os.listdir(folder)) if os.path.isdir(folder) else []
    if len(files) != 5:
        problems.append(f"{size}: {len(files)} files, expected 5")
    for f in files:
        info = subprocess.run(["sips", "-g", "pixelWidth", "-g", "pixelHeight", "-g", "hasAlpha", os.path.join(folder, f)],
                              capture_output=True, text=True, check=True).stdout
        w = info.split("pixelWidth:")[1].split()[0]; h = info.split("pixelHeight:")[1].split()[0]
        alpha = info.split("hasAlpha:")[1].split()[0]
        if f"{w}x{h}" != size or alpha != "no":
            problems.append(f"{size}/{f}: {w}x{h}, hasAlpha {alpha}")
extra = sorted(set(os.listdir(out)) - set(expected))
if extra:
    problems.append(f"unexpected sizes: {extra}")
if problems:
    print("store screenshots FAILED:\n  " + "\n  ".join(problems), file=sys.stderr)
    sys.exit(1)
print("store screenshots: 5 at 1206x2622, 5 at 1320x2868")
PY
