#!/usr/bin/env bash
# Run Ripcord's iOS tests on the "Ripcord QA" simulator.
# Usage: scripts/ios-test.sh unit|ui|e2e|build|boot [extra xcodebuild args]
#   unit  RipcordTests
#   ui    RipcordUITests without the EndToEndUITests class (or just the -only-testing: classes the caller names)
#   e2e   the app on the simulator against the real CLI, hub and relay: EndToEndUITests (the phone's side, in the
#         background) and SimulatorDriverE2ETests (the computer's side), with the local servers started and
#         stopped here. The whole run has a 15-minute limit (RIPCORD_E2E_LIMIT seconds); the status is 124 then.
#   build the app and its tests, once, for runs with RIPCORD_PREBUILT=1 on several simulators at a time
#   boot  makes and starts the simulator, and nothing else
# Creates "Ripcord QA" (iPhone 17 Pro, newest installed iOS runtime) when missing.
# Environment: RIPCORD_SIMULATOR (default "Ripcord QA") and RIPCORD_SIMULATOR_TYPE (default "iPhone-17-Pro") choose the
#   simulator and the device type it is created from; RIPCORD_STATUS_BAR=clean sets the status bar to 9:41, full
#   battery and signal after booting (the App Store screenshots); RIPCORD_PREBUILT=1 tests what `build` built and
#   builds nothing; RIPCORD_RESULT is the result bundle's path (default ios/build/test-results/<scope>-<time>.xcresult).
set -euo pipefail
export PATH="/opt/homebrew/bin:$PATH"

SCOPE="${1:-}"
[[ $# -gt 0 ]] && shift
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SIMULATOR="${RIPCORD_SIMULATOR:-Ripcord QA}"
SIMULATOR_TYPE="${RIPCORD_SIMULATOR_TYPE:-iPhone-17-Pro}"

ONLY=()
case "$SCOPE" in
  unit) ONLY=(-only-testing:RipcordTests) ;;
  ui)
    # A caller's own -only-testing narrows the run (the gallery, the store screenshots): xcodebuild adds up repeated
    # -only-testing values, so the default scope is left out then.
    ONLY=(-only-testing:RipcordUITests -skip-testing:RipcordUITests/EndToEndUITests)
    for arg in "$@"; do
      [[ "$arg" == -only-testing:* ]] && ONLY=()
    done
    ;;
  e2e) ONLY=(-only-testing:RipcordUITests/EndToEndUITests) ;;
  build|boot) ;;
  *) echo "usage: scripts/ios-test.sh unit|ui|e2e|build|boot [extra xcodebuild args]" >&2; exit 2 ;;
esac

cd "$ROOT/ios"
[[ "${RIPCORD_PREBUILT:-}" == 1 || "$SCOPE" == boot ]] || xcodegen generate --quiet

find_simulator() {
  xcrun simctl list devices -j | /usr/bin/python3 -I -c '
import json, re, sys
by_runtime = json.load(sys.stdin)["devices"]
for runtime in sorted(by_runtime, key=lambda r: [int(n) for n in re.findall(r"\d+", r.rsplit(".", 1)[-1])], reverse=True):
    if not runtime.rsplit(".", 1)[-1].startswith("iOS-"):
        continue
    for d in by_runtime[runtime]:
        if d["name"] == sys.argv[1] and d["isAvailable"]:
            print(d["udid"])
            sys.exit(0)
' "$SIMULATOR"
}
UDID=$(find_simulator)
if [[ -z "$UDID" ]]; then
  RUNTIME=$(xcrun simctl list runtimes -j | /usr/bin/python3 -I -c '
import json, re, sys
r = [x for x in json.load(sys.stdin)["runtimes"] if x["platform"] == "iOS" and x["isAvailable"]]
r.sort(key=lambda x: [int(n) for n in re.findall(r"\d+", x["version"])])
print(r[-1]["identifier"])')
  xcrun simctl create "$SIMULATOR" "com.apple.CoreSimulator.SimDeviceType.$SIMULATOR_TYPE" "$RUNTIME" >/dev/null
  UDID=$(find_simulator)
fi
echo "running $SCOPE on \"$SIMULATOR\" ($UDID)"
xcrun simctl boot "$UDID" >/dev/null 2>&1 || true
xcrun simctl bootstatus "$UDID" -b >/dev/null 2>&1 || true
if [[ "${RIPCORD_STATUS_BAR:-}" == clean ]]; then
  xcrun simctl status_bar "$UDID" override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 \
    --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100
fi

[[ "$SCOPE" == boot ]] && exit 0

mkdir -p "$ROOT/ios/build/test-results"

if [[ "$SCOPE" == build ]]; then
  # An older build's test plan must not be picked up by the prebuilt runs.
  rm -f "$ROOT"/ios/build/DerivedData/Build/Products/*.xctestrun
  exec xcodebuild build-for-testing \
    -project Ripcord.xcodeproj -scheme Ripcord \
    -destination "platform=iOS Simulator,id=$UDID" \
    -derivedDataPath "$ROOT/ios/build/DerivedData" "$@"
fi

if [[ "$SCOPE" == e2e ]]; then
  APP_ID=com.northglass.ripcord
  export PATH="$(brew --prefix rustup)/bin:$PATH"
  # shellcheck source=lib/local-servers.sh
  source "$ROOT/scripts/lib/local-servers.sh"
  STATE=$(mktemp -d "${TMPDIR:-/tmp}/ripcord-ios-e2e.XXXXXX")
  UI_PID=0 DRIVER_PID=0 WATCHDOG=0

  stop_job() { # a background job and everything it started (each runs in its own process group)
    local pid=$1
    [[ "$pid" -gt 0 ]] || return 0
    kill -TERM -- "-$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  }
  cleanup() {
    trap - EXIT TERM INT
    stop_job "$WATCHDOG"
    stop_job "$UI_PID"
    stop_job "$DRIVER_PID"
    stop_local_servers "$STATE"
    rm -rf "$STATE"
  }
  trap cleanup EXIT
  limit_reached() {
    echo "e2e: the time limit was reached; stopping" >&2
    exit 124
  }
  trap limit_reached TERM INT

  set -m
  ( sleep "${RIPCORD_E2E_LIMIT:-900}"; kill -TERM $$ ) &
  WATCHDOG=$!

  ( cd "$ROOT/cli" && cargo build )
  start_local_servers "$STATE"
  # A clean app: the run pairs from nothing.
  # Uninstalling keeps the simulator's keychain, which would hold the earlier run's relay secret that this run's
  # fresh relay does not know (its device registration answers 401), so the keychain is reset too.
  # (The app now recovers from that on its own by registering again; the reset still gives each run a clean slate.)
  xcrun simctl uninstall "$UDID" "$APP_ID" >/dev/null 2>&1 || true
  xcrun simctl keychain "$UDID" reset

  xcodebuild test \
    -project Ripcord.xcodeproj -scheme Ripcord \
    -destination "platform=iOS Simulator,id=$UDID" \
    -derivedDataPath "$ROOT/ios/build/DerivedData" \
    -resultBundlePath "$ROOT/ios/build/test-results/e2e-$(date +%Y%m%d-%H%M%S).xcresult" \
    "${ONLY[@]}" "$@" > "$STATE/ui.log" 2>&1 &
  UI_PID=$!
  (
    cd "$ROOT/ios/RipcordPackage"
    RIPCORD_E2E_HUB="http://127.0.0.1:$local_hub_port" \
    RIPCORD_E2E_RELAY="http://127.0.0.1:$local_relay_port" \
    RIPCORD_CLI="$ROOT/cli/target/debug/ripcord" \
    RIPCORD_E2E_SIMULATOR="$UDID" \
      exec swift test --filter SimulatorDriverE2ETests
  ) > "$STATE/driver.log" 2>&1 &
  DRIVER_PID=$!

  # Wait for both. If either fails the other is stopped: they only make sense together.
  ui_status="" driver_status=""
  while [[ -z "$ui_status" || -z "$driver_status" ]]; do
    if [[ -z "$ui_status" ]] && ! kill -0 "$UI_PID" 2>/dev/null; then
      wait "$UI_PID" && ui_status=0 || ui_status=$?
      if [[ "$ui_status" -ne 0 && -z "$driver_status" ]]; then stop_job "$DRIVER_PID"; driver_status=stopped; fi
    fi
    if [[ -z "$driver_status" ]] && ! kill -0 "$DRIVER_PID" 2>/dev/null; then
      wait "$DRIVER_PID" && driver_status=0 || driver_status=$?
      if [[ "$driver_status" -ne 0 && -z "$ui_status" ]]; then stop_job "$UI_PID"; ui_status=stopped; fi
    fi
    sleep 1
  done
  UI_PID=0 DRIVER_PID=0
  if [[ "$ui_status" != 0 || "$driver_status" != 0 ]]; then
    cp "$STATE/ui.log" "$ROOT/ios/build/e2e-ui.log"; cp "$STATE/driver.log" "$ROOT/ios/build/e2e-driver.log"; cp "$STATE/hub.log" "$ROOT/ios/build/e2e-hub.log"; cp "$STATE/relay.log" "$ROOT/ios/build/e2e-relay.log"
    echo "e2e FAILED (UI test: $ui_status, driver: $driver_status)" >&2
    echo "---- xcodebuild (last 60 lines)" >&2
    tail -n 60 "$STATE/ui.log" >&2
    echo "---- driver (last 60 lines)" >&2
    tail -n 60 "$STATE/driver.log" >&2
    exit 1
  fi
  grep -E "Executed [0-9]+ test|TEST (SUCCEEDED|FAILED)" "$STATE/ui.log" | tail -n 3
  grep -E "Test run with|Test .* passed|Test .* failed" "$STATE/driver.log" | tail -n 3
  echo "e2e passed"
  exit 0
fi
# The UI tests expect an app with no pairings: a run that paired (e2e) must not leak into the next one.
[[ "$SCOPE" == ui ]] && xcrun simctl uninstall "$UDID" com.northglass.ripcord >/dev/null 2>&1 || true

RESULT="${RIPCORD_RESULT:-$ROOT/ios/build/test-results/$SCOPE-$(date +%Y%m%d-%H%M%S).xcresult}"
if [[ "${RIPCORD_PREBUILT:-}" == 1 ]]; then
  # The test plan file, not the project: two runs on one project would wait for the same build database.
  exec xcodebuild test-without-building \
    -xctestrun "$(ls "$ROOT"/ios/build/DerivedData/Build/Products/*.xctestrun)" \
    -destination "platform=iOS Simulator,id=$UDID" \
    -derivedDataPath "$ROOT/ios/build/DerivedData-$UDID" \
    -resultBundlePath "$RESULT" \
    ${ONLY[@]+"${ONLY[@]}"} "$@"
fi
xcodebuild test \
  -project Ripcord.xcodeproj -scheme Ripcord \
  -destination "platform=iOS Simulator,id=$UDID" \
  -derivedDataPath "$ROOT/ios/build/DerivedData" \
  -resultBundlePath "$RESULT" \
  ${ONLY[@]+"${ONLY[@]}"} "$@"
