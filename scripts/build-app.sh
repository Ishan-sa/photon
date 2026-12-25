#!/bin/zsh
# Builds "Photon.app" (release), signs it ad-hoc and installs it in /Applications.
#   scripts/build-app.sh            build + install
#   scripts/build-app.sh --no-install
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product Photon
swift build -c release --product photon-cli
swift build -c release --product photon-mcp
swift build -c release --product photon-droplet
APP="build/Photon.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Photon "$APP/Contents/MacOS/"
cp .build/release/photon-cli "$APP/Contents/MacOS/"
cp .build/release/photon-mcp "$APP/Contents/MacOS/"
cp .build/release/photon-droplet "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"
# rebuild the icon when the artwork changes
if [[ ! -f build/AppIcon.icns || Resources/icon/photon.svg -nt build/AppIcon.icns ]]; then
  rm -rf build/AppIcon.iconset
  swift scripts/make-icon.swift build/AppIcon.iconset && iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$APP/Contents/Resources/"
codesign --force --deep -s - "$APP"
if [[ "${1:-}" != "--no-install" ]]; then
  rm -rf "/Applications/Photon.app"
  cp -R "$APP" /Applications/
  echo "Installed /Applications/Photon.app"
fi
