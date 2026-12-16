#!/bin/zsh
# Builds "Infocus Studio.app" (release), signs it ad-hoc and installs it in /Applications.
#   scripts/build-app.sh            build + install
#   scripts/build-app.sh --no-install
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product InfocusStudio
swift build -c release --product studio-cli
APP="build/Infocus Studio.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/InfocusStudio "$APP/Contents/MacOS/"
cp .build/release/studio-cli "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"
if [[ ! -f build/AppIcon.icns ]]; then swift scripts/make-icon.swift build/AppIcon.iconset && iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns; fi
cp build/AppIcon.icns "$APP/Contents/Resources/"
codesign --force --deep -s - "$APP"
if [[ "${1:-}" != "--no-install" ]]; then
  rm -rf "/Applications/Infocus Studio.app"
  cp -R "$APP" /Applications/
  echo "Installed /Applications/Infocus Studio.app"
fi
