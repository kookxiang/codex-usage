#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
MODE="${1:-run}"
pkill -x CodexUsage >/dev/null 2>&1 || true
xcodebuild -project CodexUsage.xcodeproj -scheme CodexUsage -configuration Debug -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath .build/xcode build CODE_SIGN_IDENTITY=-
APP="$PWD/.build/xcode/Build/Products/Debug/CodexUsage.app"
case "$MODE" in
  run) open -n "$APP" ;;
  --show) open -n "$APP" --args --show ;;
  --verify) open -n "$APP"; sleep 2; pgrep -x CodexUsage ;;
  --debug) lldb -- "$APP/Contents/MacOS/CodexUsage" ;;
  --logs|--telemetry) open -n "$APP"; /usr/bin/log stream --info --style compact --predicate 'process == "CodexUsage"' ;;
  *) echo "Usage: $0 [--show|--verify|--debug|--logs|--telemetry]" >&2; exit 2 ;;
esac
