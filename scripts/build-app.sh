#!/bin/bash
# Builds "Ether Wallpapers.app" into build/. Pass --install to copy it to /Applications.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product EtherWallpapers
swift build -c release --product aerial-encode

APP="build/Ether Wallpapers.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/EtherWallpapers "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"
cp .build/release/aerial-encode build/
codesign --force --sign - "$APP"
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
  osascript -e 'tell application id "com.mansfera.etherwallpapers" to quit' 2>/dev/null || true
  rm -rf "/Applications/Ether Wallpapers.app"
  cp -R "$APP" /Applications/
  echo "Installed to /Applications/Ether Wallpapers.app"
fi
