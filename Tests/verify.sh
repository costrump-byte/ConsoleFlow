#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=dist/ConsoleFlow.app/Contents/MacOS/ConsoleFlow
[[ -x "$app" ]] || Scripts/build.sh
for arch in arm64 x86_64; do xcrun lipo "$app" -verify_arch "$arch"; done
"$app" --check-formats
if [[ "${1:-}" = "--local" ]]; then
    "$app" --self-test
    "$app" --hdr-check
    Scripts/check-performance.sh
    if [[ "$(uname -m)" = "arm64" && -e /Library/Apple/usr/libexec/oah/libRosettaRuntime ]]; then
        arch -x86_64 "$app" --self-test
    fi
fi
