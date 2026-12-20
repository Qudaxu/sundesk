#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
COMPANION_DIR="$ROOT_DIR/apps/mac-companion"
CLI_DIR="$ROOT_DIR/apps/mac-cli"

SOCKET_PATH="/tmp/sundeck-m1-$$.sock"
COMPANION_PID=""

cleanup() {
  local exit_code=$?
  if [[ -n "$COMPANION_PID" ]] && kill -0 "$COMPANION_PID" 2>/dev/null; then
    kill -TERM "$COMPANION_PID" 2>/dev/null || true
    wait "$COMPANION_PID" 2>/dev/null || true
  fi
  rm -f "$SOCKET_PATH"
  exit "$exit_code"
}
trap cleanup EXIT INT TERM

echo "==> [1/5] Running Swift unit tests (mac-companion & mac-cli)"
(cd "$COMPANION_DIR" && swift test)
(cd "$CLI_DIR" && swift test)

echo "==> [2/5] Building SunDeckMacCompanion & sundeck-cli"
(cd "$COMPANION_DIR" && swift build --product SunDeckMacCompanion)
(cd "$CLI_DIR" && swift build --product sundeck-cli)

COMPANION_BIN="$COMPANION_DIR/.build/debug/SunDeckMacCompanion"
CLI_BIN="$CLI_DIR/.build/debug/sundeck-cli"

echo "==> [3/5] Verifying fail-open & --strict modes when companion is NOT running"
set +e
SUNDECK_SOCKET_PATH="$SOCKET_PATH" SUNSHINE_CLIENT_WIDTH=2560 SUNSHINE_CLIENT_HEIGHT=1600 "$CLI_BIN" session start
RC_FAILOPEN=$?
SUNDECK_SOCKET_PATH="$SOCKET_PATH" SUNSHINE_CLIENT_WIDTH=2560 SUNSHINE_CLIENT_HEIGHT=1600 "$CLI_BIN" session start --strict
RC_STRICT_UNREACHABLE=$?
SUNDECK_SOCKET_PATH="$SOCKET_PATH" "$CLI_BIN" session start --strict
RC_STRICT_MISSING_ENV=$?
set -e

if [[ "$RC_FAILOPEN" -ne 0 ]]; then
  echo "ERROR: Expected fail-open exit code 0, got $RC_FAILOPEN" >&2
  exit 1
fi
if [[ "$RC_STRICT_UNREACHABLE" -ne 3 ]]; then
  echo "ERROR: Expected --strict unreachable exit code 3, got $RC_STRICT_UNREACHABLE" >&2
  exit 1
fi
if [[ "$RC_STRICT_MISSING_ENV" -ne 2 ]]; then
  echo "ERROR: Expected --strict missing env exit code 2, got $RC_STRICT_MISSING_ENV" >&2
  exit 1
fi
echo "    Fail-open (0), unreachable --strict (3), missing env --strict (2) verified."

echo "==> [4/5] Launching SunDeckMacCompanion (socket: $SOCKET_PATH)"
SUNDECK_SOCKET_PATH="$SOCKET_PATH" SUNDECK_DISABLE_WATCHDOG=1 SUNDECK_PERSISTENT_DISPLAY=0 SUNDECK_DISABLE_ONBOARDING_AUTO=1 SUNDECK_DISABLE_SUNSHINE_COORDINATION=1 "$COMPANION_BIN" >/tmp/sundeck-companion-m1-$$.log 2>&1 &
COMPANION_PID=$!

for _ in $(seq 1 40); do
  if [[ -S "$SOCKET_PATH" ]]; then
    break
  fi
  sleep 0.1
done

if [[ ! -S "$SOCKET_PATH" ]]; then
  echo "ERROR: IPC socket $SOCKET_PATH did not appear in time." >&2
  cat /tmp/sundeck-companion-m1-$$.log >&2 || true
  exit 1
fi

STATUS_OUT="$(SUNDECK_SOCKET_PATH="$SOCKET_PATH" "$CLI_BIN" status --strict)"
echo "    Initial status: $STATUS_OUT"

BASELINE_INFO="$(swift -e '
import CoreGraphics
import ColorSync
let id = CGMainDisplayID()
let uuid = CGDisplayCreateUUIDFromDisplayID(id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String } ?? ""
print("\(id) \(CGDisplayVendorNumber(id)) \(CGDisplayModelNumber(id)) \(uuid)")
')"
read -r BASELINE_MAIN_ID BASELINE_VENDOR BASELINE_MODEL BASELINE_UUID <<< "$BASELINE_INFO"
echo "    Baseline CGMainDisplayID: $BASELINE_MAIN_ID (vendor=$BASELINE_VENDOR model=$BASELINE_MODEL)"

echo "==> [5/5] Verifying DoD #1, DoD #2, and DoD #3"
START_RES="$(
  SUNDECK_SOCKET_PATH="$SOCKET_PATH" \
  SUNSHINE_CLIENT_WIDTH=2560 \
  SUNSHINE_CLIENT_HEIGHT=1600 \
  SUNSHINE_CLIENT_FPS=60 \
  "$CLI_BIN" session start --strict
)"
echo "    DoD #1 session start response: $START_RES"

VIRTUAL_DISPLAY_ID="$(python3 -c '
import json, sys
d = json.loads(sys.argv[1])
assert d["ok"] is True
assert d["applied_logical_width"] == 1280
assert d["applied_logical_height"] == 800
assert d["hidpi"] is True
assert d["power_assertion_active"] is False
print(d["display_id"])
' "$START_RES")"

swift - "$VIRTUAL_DISPLAY_ID" <<'SWIFT'
import Foundation
import CoreGraphics

let expectedID = CGDirectDisplayID(UInt32(CommandLine.arguments[1])!)
let mainID = CGMainDisplayID()
guard mainID == expectedID else {
    fputs("ERROR: CGMainDisplayID()=\(mainID), expected \(expectedID)\n", stderr)
    exit(1)
}
guard let mode = CGDisplayCopyDisplayMode(expectedID) else {
    fputs("ERROR: Could not read CGDisplayCopyDisplayMode for \(expectedID)\n", stderr)
    exit(1)
}
guard mode.width == 1280 && mode.height == 800 && mode.pixelWidth > mode.width else {
    fputs("ERROR: Unexpected mode \(mode.width)x\(mode.height) px=\(mode.pixelWidth)x\(mode.pixelHeight)\n", stderr)
    exit(1)
}
print("    Verified WindowServer Main HiDPI Display #\(expectedID): \(mode.width)x\(mode.height) (backing \(mode.pixelWidth)x\(mode.pixelHeight))")
SWIFT

# DoD #2: session stop completes within 1000ms and restores baseline main display
STOP_T0_MS="$(python3 -c 'import time; print(int(time.time()*1000))')"
STOP_RES="$(SUNDECK_SOCKET_PATH="$SOCKET_PATH" "$CLI_BIN" session stop --strict)"
STOP_T1_MS="$(python3 -c 'import time; print(int(time.time()*1000))')"
STOP_ELAPSED_MS=$((STOP_T1_MS - STOP_T0_MS))
echo "    DoD #2 session stop response (${STOP_ELAPSED_MS}ms): $STOP_RES"

python3 -c '
import json, sys
d = json.loads(sys.argv[1])
expected_id = int(sys.argv[2])
elapsed = int(sys.argv[3])
assert d["ok"] is True
assert d["destroyed_display_id"] == expected_id
assert d["power_assertion_released"] is False
assert elapsed < 1000, f"session stop took {elapsed}ms (>= 1000ms)"
' "$STOP_RES" "$VIRTUAL_DISPLAY_ID" "$STOP_ELAPSED_MS"

swift - "$VIRTUAL_DISPLAY_ID" "$BASELINE_MAIN_ID" "$BASELINE_VENDOR" "$BASELINE_MODEL" "$BASELINE_UUID" <<'SWIFT'
import Foundation
import CoreGraphics
import ColorSync

let removedID = CGDirectDisplayID(UInt32(CommandLine.arguments[1])!)
let baselineID = CGDirectDisplayID(UInt32(CommandLine.arguments[2])!)
let baselineVendor = UInt32(CommandLine.arguments[3])!
let baselineModel = UInt32(CommandLine.arguments[4])!
let baselineUUID = CommandLine.arguments[5]

var count: UInt32 = 0
CGGetOnlineDisplayList(0, nil, &count)
var list = [CGDirectDisplayID](repeating: 0, count: Int(count))
var actual: UInt32 = 0
CGGetOnlineDisplayList(count, &list, &actual)
let online = Array(list.prefix(Int(actual)))

if online.contains(removedID) {
    fputs("ERROR: Virtual display \(removedID) is still online after session stop\n", stderr)
    exit(1)
}
let currentMain = CGMainDisplayID()
let currentUUID = CGDisplayCreateUUIDFromDisplayID(currentMain).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String } ?? ""
let matchesBaseline = (currentMain == baselineID) ||
    (!baselineUUID.isEmpty && currentUUID == baselineUUID) ||
    (CGDisplayVendorNumber(currentMain) == baselineVendor && CGDisplayModelNumber(currentMain) == baselineModel)

guard currentMain != 0 && currentMain != removedID && matchesBaseline else {
    fputs("ERROR: Main display after stop is \(currentMain) (vendor=\(CGDisplayVendorNumber(currentMain)) model=\(CGDisplayModelNumber(currentMain))), expected baseline \(baselineID) (vendor=\(baselineVendor) model=\(baselineModel))\n", stderr)
    exit(1)
}
print("    Verified display #\(removedID) destroyed and baseline main display restored (active main=#\(currentMain)).")
SWIFT

# DoD #3: kill -9 crash cleanup
CRASH_RES="$(
  SUNDECK_SOCKET_PATH="$SOCKET_PATH" \
  SUNSHINE_CLIENT_WIDTH=2560 \
  SUNSHINE_CLIENT_HEIGHT=1600 \
  SUNSHINE_CLIENT_FPS=60 \
  "$CLI_BIN" session start --strict
)"
CRASH_DISPLAY_ID="$(python3 -c 'import json, sys; print(json.loads(sys.argv[1])["display_id"])' "$CRASH_RES")"
echo "    DoD #3 created display #$CRASH_DISPLAY_ID, sending SIGKILL (kill -9) to PID $COMPANION_PID..."
kill -9 "$COMPANION_PID"
wait "$COMPANION_PID" 2>/dev/null || true
COMPANION_PID=""

DISAPPEARED=0
for _ in $(seq 1 30); do
  if swift - "$CRASH_DISPLAY_ID" "$BASELINE_MAIN_ID" "$BASELINE_VENDOR" "$BASELINE_MODEL" "$BASELINE_UUID" <<'SWIFT' 2>/dev/null
import CoreGraphics
import ColorSync
let crashID = CGDirectDisplayID(UInt32(CommandLine.arguments[1])!)
let baselineID = CGDirectDisplayID(UInt32(CommandLine.arguments[2])!)
let baselineVendor = UInt32(CommandLine.arguments[3])!
let baselineModel = UInt32(CommandLine.arguments[4])!
let baselineUUID = CommandLine.arguments[5]
var count: UInt32 = 0
CGGetOnlineDisplayList(0, nil, &count)
var list = [CGDirectDisplayID](repeating: 0, count: Int(count))
var actual: UInt32 = 0
CGGetOnlineDisplayList(count, &list, &actual)
let online = Array(list.prefix(Int(actual)))
let currentMain = CGMainDisplayID()
let currentUUID = CGDisplayCreateUUIDFromDisplayID(currentMain).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String } ?? ""
let matchesBaseline = (currentMain == baselineID) ||
    (!baselineUUID.isEmpty && currentUUID == baselineUUID) ||
    (CGDisplayVendorNumber(currentMain) == baselineVendor && CGDisplayModelNumber(currentMain) == baselineModel)
if online.contains(crashID) || currentMain == 0 || currentMain == crashID || !matchesBaseline {
    exit(1)
}
SWIFT
  then
    DISAPPEARED=1
    break
  fi
  sleep 0.1
done

if [[ "$DISAPPEARED" -ne 1 ]]; then
  echo "ERROR: Virtual display #$CRASH_DISPLAY_ID remained online or baseline display did not recover after kill -9" >&2
  exit 1
fi
echo "    DoD #3 verified: virtual display #$CRASH_DISPLAY_ID disappeared automatically and baseline display is healthy."

rm -f /tmp/sundeck-companion-m1-$$.log

echo ""
echo "================================================================"
echo "Milestone 1 automated verification PASSED (DoD #1, #2, #3)."
echo "For DoD #4 (manual verification once official Sunshine is installed):"
echo "  Global Prep Commands -> Do Command:"
echo "    $CLI_BIN session start"
echo "  Global Prep Commands -> Undo Command:"
echo "    $CLI_BIN session stop"
echo "================================================================"
