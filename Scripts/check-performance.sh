#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
app=dist/ConsoleFlow.app/Contents/MacOS/ConsoleFlow
if [[ ! -x "$app" ]]; then Scripts/build.sh; fi
"$app" --performance-check "$PWD/.build/Performance.png"
