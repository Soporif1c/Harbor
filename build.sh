#!/bin/zsh
set -euo pipefail
cd "$0:A:h"
mode=${1:-release}
[[ "$mode" == release || "$mode" == debug ]] || { echo "Usage: ./build.sh [release|debug] [arm64|x86_64]" >&2; exit 2; }
[[ ! -L dist ]] || { echo "dist must not be a symlink" >&2; exit 1; }
# CI may use an Intel host when Apple Silicon runners are unavailable.
# Keep the release binary separate from the host's native test products.
target=${2:-$(uname -m)}
[[ "$target" == arm64 || "$target" == x86_64 ]] || { echo "Unsupported build architecture" >&2; exit 2; }
build_args=(-c "$mode")
if [[ "$target" != "$(uname -m)" ]]; then
  build_args+=(--arch "$target" --scratch-path "$PWD/.build/cross-$target")
fi
./swift-local build "${build_args[@]}"
bin=$(./swift-local build "${build_args[@]}" --show-bin-path)
stage=$(mktemp -d "$PWD/.build/package.XXXXXXXX")
# Only this temporary directory contains an unpacked app.
trap 'rm -rf "$stage"' EXIT
app="$stage/Harbor.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" dist
cp LICENSE "$app/Contents/Resources/Harbor-LICENSE.txt"
cp Resources/Harbor.icns Resources/SwiftTerm-LICENSE.txt Resources/UpdatePublicKey.txt "$app/Contents/Resources/"
cp Resources/Info.plist "$app/Contents/"
cp "$bin/Harbor" "$app/Contents/MacOS/Harbor"
if [[ "$mode" == "release" ]]; then
  # The linker can retain absolute local paths in the symbol table.
  # Strip only the staged binary, then sign the final bundle below.
  /usr/bin/strip -S -x "$app/Contents/MacOS/Harbor"
fi
[[ "$(lipo -archs "$app/Contents/MacOS/Harbor")" == "$target" ]] || { echo "Unexpected architecture" >&2; exit 1; }
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
if [[ "$mode" == "release" ]]; then
  ditto -c -k --norsrc --noextattr --keepParent "$app" "$stage/Harbor-macOS.zip"
  # Only ship project files. Never recursively zip user-created files or follow links.
  sources=(LICENSE Package.swift build.sh swift-local .gitignore README.md README.ru.md Docs/Guide.md Docs/Guide.ru.md
    Docs/Media/{support.svg,icon.png,icons.png,icons-ru.png,overview.png,workspace.png,session.gif,overview-ru.png,workspace-ru.png,session-ru.gif}
    Sources/Harbor/*.swift Resources/{Info.plist,Harbor.icns,Icon.swift,SwiftTerm-LICENSE.txt,UpdatePublicKey.txt}
    .github/FUNDING.yml .github/workflows/release.yml Packaging/{Artwork.swift,dmg.py,dmg.sh,requirements.txt,Sign.swift,release.md}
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
else
  ditto -c -k --norsrc --noextattr --keepParent "$app" "$stage/Harbor-Debug.zip"
  /usr/bin/unzip -tq "$stage/Harbor-Debug.zip"
fi

# Migrate the single output path used by older builds. Never search the Mac
# for other copies or touch an installed or running application.
if [[ -e dist/Harbor.app || -L dist/Harbor.app ]]; then
  [[ -d dist/Harbor.app && ! -L dist/Harbor.app ]] || { echo "Unexpected dist/Harbor.app" >&2; exit 1; }
  codesign --verify --deep --strict dist/Harbor.app
  swift -module-cache-path "$PWD/.build/modules" - <<'SWIFT'
import AppKit
let fm = FileManager.default
let app = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("dist/Harbor.app")
guard app.resolvingSymlinksInPath().path == app.path,
      Bundle(url: app)?.bundleIdentifier == "local.harbor.ssh",
      Bundle(url: app)?.executableURL?.lastPathComponent == "Harbor",
      !NSWorkspace.shared.runningApplications.contains(where: { $0.bundleURL?.resolvingSymlinksInPath().path == app.path }) else {
    fputs("Unexpected or running dist/Harbor.app. Leaving it in place.\n", stderr)
    exit(1)
}
try fm.trashItem(at: app, resultingItemURL: nil)
SWIFT
fi

if [[ "$mode" == debug ]]; then
  mv "$stage/Harbor-Debug.zip" dist/
else
  mv "$stage/Harbor-macOS.zip" "$stage/Harbor-Source.zip" dist/
  # Never pair an older installer or signature with new ZIPs.
  for asset in Harbor.dmg Harbor-macOS.zip.sig; do
    if [[ -f dist/$asset ]]; then mv "dist/$asset" "$stage/old-$asset"; fi
  done
  (cd dist && shasum -a 256 Harbor-macOS.zip Harbor-Source.zip > SHA256SUMS.txt)
fi
