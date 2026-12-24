#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
MIN=12.0
ARCHS="${ARCHS:-arm64 x86_64}"
base="$PWD/.build"
mkdir -p "$base" "$PWD/dist"
stage="$(mktemp -d "$base/stage-XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/ConsoleFlow.app"
bin="$app/Contents/MacOS"; resources="$app/Contents/Resources"
mkdir -p "$bin" "$resources"
cp Resources/Info.plist "$app/Contents/"
cp Resources/ConsoleFlow.icns Resources/Console.metal "$resources/"
cp -R Resources/en.lproj Resources/zh-Hans.lproj "$resources/"
cp LICENSE "$resources/LICENSE.txt"
for table in "$resources"/*.lproj/*.strings; do plutil -lint "$table" >/dev/null; done
# A source fallback also supports Xcode installs without the optional Metal toolchain.
if [[ "${SKIP_METAL:-0}" != 1 ]] && xcrun -sdk macosx metal --version >/dev/null 2>&1; then
    xcrun -sdk macosx metal -O3 -mmacosx-version-min="$MIN" -c Resources/Console.metal -o "$stage/Console.air"
    xcrun -sdk macosx metallib "$stage/Console.air" -o "$resources/Console.metallib"
    cp "$resources/Console.metallib" "$base/Console.metallib"
else
    echo "Metal source will be compiled by the app at launch." >&2
fi
files=()
for arch in $ARCHS; do
    case "$arch" in arm64|x86_64) ;; *) echo "Unknown architecture: $arch" >&2; exit 2;; esac
    target="$arch-apple-macos$MIN"
    xcrun clang -target "$target" -O2 -fobjc-arc -c Sources/Interop/DeviceSettings.m -o "$stage/settings-$arch.o"
    xcrun swiftc -swift-version 5 -target "$target" -parse-as-library -O -whole-module-optimization \
        -import-objc-header Sources/Interop/DeviceSettings.h Sources/ConsoleFlow/*.swift "$stage/settings-$arch.o" \
        -Xlinker -weak_framework -Xlinker MetalFX -o "$stage/ConsoleFlow-$arch"
    files+=("$stage/ConsoleFlow-$arch")
done
xcrun lipo -create "${files[@]}" -output "$bin/ConsoleFlow"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
plutil -lint "$app/Contents/Info.plist"
xcrun lipo -archs "$bin/ConsoleFlow"
target="$PWD/dist/ConsoleFlow.app"
if [[ -e "$target" ]]; then mv "$target" "$stage/prior.app"; fi
if ! mv "$app" "$target"; then
    if [[ -e "$stage/prior.app" ]]; then mv "$stage/prior.app" "$target"; fi
    exit 1
fi
printf '%s\n' "$target"
