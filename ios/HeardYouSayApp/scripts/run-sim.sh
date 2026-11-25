#!/bin/bash
# Build, install and launch Heard You Say in a headless iOS simulator (no Simulator.app window).
#   ios/HeardYouSayApp/scripts/run-sim.sh <sim-udid> [extra launch args, e.g. -HYSAutoStart YES -HYSCheckPricesInCloud NO]
# Env:
#   HYS_FIREBASE_PLIST   path to GoogleService-Info.plist (kept outside the repo); without it: phone model only
#   HYS_DERIVED          derived data folder (default: /tmp/hys-derived)
#   HYS_APPCHECK_TOKEN_FILE  file (0600, outside the repo) with the App Check debug token, passed to the app's env
#   HYS_CONSOLE          file for the app's stdout (HYS-* log lines); default: launch without console capture
set -euo pipefail
UDID="${1:?simulator udid}"; shift
HERE="$(cd "$(dirname "$0")/.." && pwd)"
DD="${HYS_DERIVED:-/tmp/hys-derived}"
cd "$HERE"
command -v xcodegen >/dev/null && xcodegen generate --quiet
xcrun simctl bootstatus "$UDID" -b >/dev/null
taskpolicy -b nice -n 15 xcodebuild -project HeardYouSay.xcodeproj -scheme HeardYouSay -destination "id=$UDID" \
  -derivedDataPath "$DD" build HYS_FIREBASE_PLIST="${HYS_FIREBASE_PLIST:-}" -quiet
APP="$DD/Build/Products/Debug-iphonesimulator/HeardYouSay.app"
xcrun simctl install "$UDID" "$APP"
xcrun simctl terminate "$UDID" com.retailbox.heardyousay 2>/dev/null || true
if [ -n "${HYS_APPCHECK_TOKEN_FILE:-}" ]; then export SIMCTL_CHILD_FIRAAppCheckDebugToken="$(cat "$HYS_APPCHECK_TOKEN_FILE")"; fi
if [ -n "${HYS_CONSOLE:-}" ]; then
  xcrun simctl launch --console-pty --terminate-running-process "$UDID" com.retailbox.heardyousay "$@" > "$HYS_CONSOLE" 2>&1 &
  echo "app launched, console → $HYS_CONSOLE (pid $!)"
else
  xcrun simctl launch --terminate-running-process "$UDID" com.retailbox.heardyousay "$@"
fi
