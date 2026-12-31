#!/bin/zsh
set -eu
cd "$0:A:h"
mode=${1:-release}
./swift-local build -c "$mode"
stage=$(mktemp -d "$PWD/.build/package.XXXXXXXX")
cleanup() {
  if [[ ! -e dist/Harbor.app && -e "$stage/previous.app" ]]; then
    mv "$stage/previous.app" dist/Harbor.app
  fi
  rm -rf "$stage"
}
trap cleanup EXIT
app="$stage/Harbor.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" dist
cp Resources/Harbor.icns Resources/SwiftTerm-LICENSE.txt Resources/UpdatePublicKey.txt "$app/Contents/Resources/"
cp Resources/Info.plist "$app/Contents/"
cp ".build/$mode/Harbor" "$app/Contents/MacOS/Harbor"
if [[ "$mode" == "release" ]]; then
  # The linker can retain absolute local paths in the symbol table.
  # Strip only the staged binary, then sign the final bundle below.
  /usr/bin/strip -S -x "$app/Contents/MacOS/Harbor"
fi
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
if [[ "$mode" == "release" ]]; then
  ditto -c -k --norsrc --noextattr --keepParent "$app" "$stage/Harbor-macOS.zip"
  # Only ship project files. Never recursively zip user-created files or follow links.
  sources=(Package.swift build.sh swift-local .gitignore README.md README.ru.md Docs/Guide.md Docs/Guide.ru.md
    Docs/Media/{icon.png,overview.png,workspace.png,session.gif,overview-ru.png,workspace-ru.png,session-ru.gif}
    Sources/Harbor/*.swift Resources/{Info.plist,Harbor.icns,Icon.swift,SwiftTerm-LICENSE.txt,UpdatePublicKey.txt}
    .github/workflows/release.yml Packaging/{Artwork.swift,dmg.py,dmg.sh,requirements.txt,Sign.swift,release.md}
    Tests/HarborTests/*.swift Tests/Integration/{local-ssh.sh,fixture.cjs}
    Vendor/SwiftTerm/**/*.(swift|md|metal))
  for src in "${sources[@]}"; do
    [[ -f "$src" && ! -L "$src" ]] || { echo "Invalid source file" >&2; exit 1; }
  done
  if LC_ALL=C /usr/bin/grep -aEq -- '-----BEGIN ([A-Z0-9]+ )?PRIVATE KEY-----[[:space:]]*$|^PuTTY-User-Key-File-' "${sources[@]}"; then
    echo "Packaging stopped: private key header in project files" >&2
    exit 1
  else
    [[ $? -eq 1 ]] || { echo "Source scan failed" >&2; exit 1; }
  fi
  if LC_ALL=C /usr/bin/grep -aFq -e "$HOME/" -e "$PWD/" -- "$app/Contents/MacOS/Harbor" "${sources[@]}"; then
    echo "Packaging stopped: local build or home path in release files" >&2
    exit 1
  else
    [[ $? -eq 1 ]] || { echo "Path scan failed" >&2; exit 1; }
  fi
  /usr/bin/zip -Xq "$stage/Harbor-Source.zip" "${sources[@]}"
  for archive in "$stage"/*.zip; do /usr/bin/unzip -tq "$archive"; done
fi
# Keep the previous bundle intact in the build cache while replacing it.
if [[ -e dist/Harbor.app ]]; then mv dist/Harbor.app "$stage/previous.app"; fi
mv "$app" dist/Harbor.app
if [[ "$mode" == "release" ]]; then
  mv "$stage/Harbor-macOS.zip" "$stage/Harbor-Source.zip" dist/
  # Never pair an older installer or signature with new ZIPs.
  for asset in Harbor.dmg Harbor-macOS.zip.sig; do
    if [[ -f dist/$asset ]]; then mv "dist/$asset" "$stage/old-$asset"; fi
  done
  (cd dist && shasum -a 256 Harbor-macOS.zip Harbor-Source.zip > SHA256SUMS.txt)
fi
