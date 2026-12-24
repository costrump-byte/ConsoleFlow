#!/bin/bash
# Locally sign and package the application. Never uploads to GitHub or Apple.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "${1:-}" != "--existing" ]]; then
    ARCHS="arm64 x86_64" Scripts/build.sh
fi
app=dist/ConsoleFlow.app
exe="$app/Contents/MacOS/ConsoleFlow"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
name="ConsoleFlow-$version-macOS-universal"
for arch in arm64 x86_64; do xcrun lipo "$exe" -verify_arch "$arch"; done
codesign --verify --deep --strict "$app"
for a in arm64 x86_64; do
    xcrun otool -arch "$a" -l "$exe" > ".build/$a-linkage.txt"
    grep -q 'minos 12.0' ".build/$a-linkage.txt"
    if grep -q 'MetalFX.framework/' ".build/$a-linkage.txt"; then
        grep -B3 'MetalFX.framework/' ".build/$a-linkage.txt" | grep -q 'LC_LOAD_WEAK_DYLIB'
    fi
done
temp="$(mktemp -d "$PWD/.build/package-XXXXXX")"
trap 'rm -rf "$temp"' EXIT
ditto -c -k --norsrc --keepParent "$app" "$temp/$name.zip"
unzip -tq "$temp/$name.zip"
ditto -x -k "$temp/$name.zip" "$temp/verify"
codesign --verify --deep --strict "$temp/verify/ConsoleFlow.app"
cmp "$exe" "$temp/verify/ConsoleFlow.app/Contents/MacOS/ConsoleFlow"
mv "$temp/$name.zip" dist/
(cd dist && shasum -a 256 "$name.zip" >"$name.zip.sha256" && shasum -a 256 -c "$name.zip.sha256")
