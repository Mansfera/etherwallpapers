#!/bin/bash
# Rebuilds the app icon from generate.py: EtherWallpapers.icon (Icon Composer), then
# Resources/Assets.car (glass icon, macOS 26+) and Resources/AppIcon.icns (older macOS), plus
# preview.png. The output is in git, so build-app.sh needs neither Xcode's icon tools nor this script.
# Requires: uv (for shapely), Xcode 26+ (actool, Icon Composer's ictool), ImageMagick.
set -euo pipefail
cd "$(dirname "$0")"
ICTOOL="$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool"

uv run --quiet --with shapely python generate.py

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cp -R EtherWallpapers.icon "$TMP/AppIcon.icon"
mkdir "$TMP/out"
xcrun actool "$TMP/AppIcon.icon" --compile "$TMP/out" --app-icon AppIcon --platform macosx \
    --minimum-deployment-target 15.0 --target-device mac \
    --output-partial-info-plist "$TMP/out/partial.plist" >/dev/null
cp "$TMP/out/Assets.car" "$TMP/out/AppIcon.icns" ..

# Preview: Default, Dark, Clear and Tinted renditions side by side.
for rendition in Default Dark ClearDark TintedDark; do
    "$ICTOOL" EtherWallpapers.icon --export-image --output-file "$TMP/$rendition.png" --platform macOS \
        --rendition "$rendition" --width 512 --height 512 --scale 1 >/dev/null
done
magick "$TMP"/{Default,Dark,ClearDark,TintedDark}.png +append preview.png
echo "Icon rebuilt (preview: Resources/Icon/preview.png)"
