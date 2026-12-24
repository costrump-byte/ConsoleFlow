#!/bin/bash
# Only the synthetic test window is captured. Never capture the display.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
log="$PWD/.build/ui-run.log"
app=dist/ConsoleFlow.app/Contents/MacOS/ConsoleFlow
"$app" --ui-check "$PWD/.build/view.png" >"$log" 2>".build/ui-run.err" &
pid=$!
sleep 3
id="$(awk '/^WINDOW_ID [0-9]+$/{print $2;exit}' "$log")"
if [[ -n "$id" && "$id" != 0 ]] && kill -0 "$pid" && [[ "$(xcrun swift -e 'import CoreGraphics; print(CGPreflightScreenCaptureAccess())')" = true ]]; then
    screencapture -x -o -l "$id" "$PWD/.build/Window.png" || true
fi
wait "$pid"
cat "$log"
