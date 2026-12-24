#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
Scripts/build.sh
dist/ConsoleFlow.app/Contents/MacOS/ConsoleFlow --self-test
