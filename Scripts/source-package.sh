#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p dist
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
# Include project files only. Never infer the source bundle from the whole
# worktree: build directories may contain measurements and local device info.
python3 - "$version" <<'PY'
from pathlib import Path
import sys, zipfile
name = "ConsoleFlow-" + sys.argv[1]
files = [Path(n) for n in [".gitignore", "README.md", "CHANGELOG.md"]]
for license_file in ("LICENSE", "LICENSE.md", "LICENSE.txt", "NOTICE", "NOTICE.md"):
    if Path(license_file).is_file():
        files.append(Path(license_file))
for folder, extensions in [
    ("Sources", {".swift", ".h", ".m"}), ("Scripts", {".sh", ".swift"}),
    ("Tests", {".sh", ".swift"}), ("Resources", {".metal", ".icns", ".plist", ".strings"}),
    ("docs", {".md", ".png"}), (".github", {".yml", ".yaml", ".md"})
]:
    files.extend(p for p in Path(folder).rglob("*") if p.is_file() and p.suffix in extensions)
archive = Path("dist") / (name + "-source.zip")
with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as bundle:
    for p in sorted(files):
        if p.is_symlink() or not p.resolve().is_relative_to(Path.cwd()):
            raise RuntimeError("Refusing non-project file " + str(p))
        bundle.write(p, name + "/" + p.as_posix())
with zipfile.ZipFile(archive) as bundle:
    if bundle.testzip() is not None:
        raise RuntimeError("Archive integrity check failed")
print(archive, len(files), "files")
PY
(cd dist && shasum -a 256 "ConsoleFlow-$version-source.zip" >"ConsoleFlow-$version-source.zip.sha256")
