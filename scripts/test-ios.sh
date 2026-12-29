#!/usr/bin/env bash
# Run the iOS unit tests (oneshotTests) on a dedicated simulator named "Roomeet Tests".
# Never touches other simulators (e.g. the ones you're running the app on by hand).
#
#   scripts/test-ios.sh                 # all tests
#   scripts/test-ios.sh -only-testing:oneshotTests/CheckInDTOTests   # extra xcodebuild args pass through
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT="$ROOT/oneshot/oneshot.xcodeproj"
SCHEME="oneshot"
SIM_NAME="Roomeet Tests"
SIM_TYPE="iPhone 17"
ENV_FILE="$ROOT/oneshot/oneshot/Config/Environment.swift"

if [[ ! -f "$ENV_FILE" ]]; then
  echo "error: $ENV_FILE is missing." >&2
  echo "  It's gitignored but required to build. Copy oneshot/oneshot/Config/Environment.swift.template" >&2
  echo "  to Environment.swift and fill in your Supabase URL / anon key (or copy it from your main checkout)." >&2
  exit 2
fi

# Print "<udid> <state>" for the first available simulator with this exact name.
find_sim() {
  xcrun simctl list devices -j | /usr/bin/python3 -c '
import json, sys
name = sys.argv[1]
for runtime, devs in json.load(sys.stdin)["devices"].items():
    for d in devs:
        if d["name"] == name and d.get("isAvailable", True):
            print(d["udid"], d["state"]); sys.exit(0)
' "$1"
}

# Find (or create) the dedicated simulator by exact name.
read -r udid state <<<"$(find_sim "$SIM_NAME")" || true

if [[ -z "$udid" ]]; then
  echo "Creating simulator \"$SIM_NAME\" ($SIM_TYPE)…"
  udid="$(xcrun simctl create "$SIM_NAME" "$SIM_TYPE")"
  state="Shutdown"
fi
if [[ "$state" != "Booted" ]]; then
  echo "Booting \"$SIM_NAME\" ($udid)…"
  xcrun simctl boot "$udid" 2>/dev/null || true
  xcrun simctl bootstatus "$udid" -b >/dev/null
fi

RESULTS="$(mktemp -d)/RoomeetTests.xcresult"
LOG="$(mktemp -t roomeet-tests).log"

echo "Running unit tests on \"$SIM_NAME\" ($udid)…"
set +e
xcodebuild test \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -destination "id=$udid" \
  -only-testing:oneshotTests \
  -resultBundlePath "$RESULTS" \
  "$@" >"$LOG" 2>&1
status=$?
set -e

echo
echo "── Summary ─────────────────────────────────────"
# Compile errors and failed assertions (deduplicated), then failed test cases.
grep -E "error: " "$LOG" | sort -u | head -50 || true
grep -E "^Test Case .* failed" "$LOG" | sort -u | head -50 || true
# Counts line(s), e.g. "Executed 60 tests, with 0 failures (0 unexpected) in 1.2 (1.3) seconds".
grep -E "Executed [0-9]+ tests?, with" "$LOG" | tail -1 || true

if [[ $status -ne 0 ]]; then
  echo "FAILED (xcodebuild exit $status). Full log: $LOG"
  echo "Result bundle: $RESULTS"
  exit "$status"
fi
echo "PASSED. Full log: $LOG"
