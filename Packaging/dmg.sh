#!/bin/zsh
set -euo pipefail
cd "$0:A:h/.."
[[ ! -L dist && -f dist/Harbor-macOS.zip ]] || { echo "Run ./build.sh first" >&2; exit 1; }
mkdir -p .build
work=$(mktemp -d "$PWD/.build/installer.XXXXXXXX")
mount="$work/mount"
mounted=0
cleanup() {
  if (( mounted )); then hdiutil detach "$mount" >/dev/null || return; fi
  rm -rf "$work"
}
trap cleanup EXIT
# Package the exact same bundle the updater will install.
ditto -x -k dist/Harbor-macOS.zip "$work"
app="$work/Harbor.app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
codesign --verify --deep --strict "$app"
mkdir "$mount"
if [[ ! -x .build/packenv/bin/python ]]; then
  python3 -m venv .build/packenv
fi
.build/packenv/bin/python -m pip install --disable-pip-version-check --require-hashes --only-binary=:all: -r Packaging/requirements.txt
swiftc -parse-as-library -module-cache-path "$PWD/.build/modules" Sources/Harbor/Design.swift Packaging/Artwork.swift -o "$work/artwork"
"$work/artwork" "$version" "$work"
.build/packenv/bin/dmgbuild -s Packaging/dmg.py "-Dapp=$app" "-Dbackground=$work/install.png" "Harbor $version" "$work/Harbor.dmg"
hdiutil verify "$work/Harbor.dmg" >/dev/null
hdiutil attach -nobrowse -readonly -mountpoint "$mount" "$work/Harbor.dmg" >/dev/null
mounted=1
codesign --verify --strict "$mount/Harbor.app"
diff -qr "$app" "$mount/Harbor.app"
[[ "$(readlink "$mount/Applications")" == /Applications ]]
[[ -s "$mount/.background.tiff" ]]
.build/packenv/bin/python - "$mount" <<'PY'
from ds_store import DSStore
from pathlib import Path
import sys
disk = Path(sys.argv[1])
with DSStore.open(str(disk / ".DS_Store"), "r") as db:
    items = {e.filename: e.value for e in db if e.code == b"Iloc"}
    assert items == {"Harbor.app": (158, 282), "Applications": (522, 282)}, items
for entry in disk.iterdir():
    if not entry.is_symlink() and entry.is_file():
        assert str(Path.home()).encode() not in entry.read_bytes()
PY
hdiutil detach "$mount" >/dev/null
mounted=0
mv "$work/Harbor.dmg" dist/Harbor.dmg
(cd dist && shasum -a 256 Harbor.dmg Harbor-macOS.zip Harbor-Source.zip > SHA256SUMS.txt)
