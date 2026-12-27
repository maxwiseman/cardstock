#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/.build/Xcode/Build/Products/Debug/Cardstock.app"
if [[ -x "$app/Contents/MacOS/Cardstock" ]]; then
    pkill -f "^$app/Contents/MacOS/Cardstock( |$)" || true
fi
xcodebuild -quiet -jobs "${CARDSTOCK_BUILD_JOBS:-2}" -project Cardstock.xcodeproj -scheme Cardstock -configuration Debug \
    -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$PWD/.build/Xcode" build
case "${1:-run}" in
    run) open -n "$app" ;;
    --verify) open -n "$app"; sleep 1; pgrep -x Cardstock >/dev/null ;;
    --demo-progress) open -n "$app" --args --demo-progress ;;
    --demo-math) open -n "$app" --args --demo-progress --demo-math ;;
    --demo-light) open -n "$app" --args --demo-progress --demo-math --demo-light ;;
    --verify-cloud) open -n "$app" --args --demo-progress --verify-cloud ;;
    --debug) lldb "$app/Contents/MacOS/Cardstock" ;;
    --logs|--telemetry) open -n "$app"; /usr/bin/log stream --style compact --info --predicate 'process == "Cardstock"' ;;
    *) echo "usage: $0 [run|--verify|--demo-progress|--demo-math|--demo-light|--verify-cloud|--debug|--logs|--telemetry]" >&2; exit 2 ;;
esac
