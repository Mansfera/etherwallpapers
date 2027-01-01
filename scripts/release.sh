#!/bin/bash
# Builds a release, publishes it on GitHub and updates the Homebrew cask in Mansfera/homebrew-tap.
# usage: scripts/release.sh <version>, e.g. scripts/release.sh 0.1.1
set -euo pipefail
[ $# -eq 1 ] || { echo "usage: scripts/release.sh <version>, e.g. scripts/release.sh 0.1.1"; exit 1; }
V="$1"
[[ "$V" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "The version must look like 1.2.3"; exit 1; }
cd "$(dirname "$0")/.."
[ -z "$(git status --porcelain)" ] || { echo "Commit or stash your changes first: the release is built from HEAD."; exit 1; }
! git rev-parse -q --verify "refs/tags/v$V" >/dev/null || { echo "v$V is already tagged."; exit 1; }

# The build number counts from the last commit, so a failed run that's tried again doesn't bump it twice.
mkdir -p build
git show HEAD:Resources/Info.plist > build/Info.head.plist
BUILD=$(( $(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" build/Info.head.plist) + 1 ))
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $V" Resources/Info.plist
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" Resources/Info.plist
scripts/build-app.sh

rm -rf build/dmg dist && mkdir -p build/dmg dist
ditto "build/Ether Wallpapers.app" "build/dmg/Ether Wallpapers.app"
ln -s /Applications build/dmg/Applications
DMG="dist/Ether-Wallpapers-$V.dmg"
hdiutil create -volname "Ether Wallpapers" -srcfolder build/dmg -ov -format UDZO "$DMG" >/dev/null
rm -rf build/dmg  # the staging copy of the app is only needed inside the DMG
SHA=$(shasum -a 256 "$DMG" | cut -d' ' -f1)
echo "DMG $DMG  sha256 $SHA"

git add Resources/Info.plist
git diff --cached --quiet || git commit -q -m "Release $V"
git tag "v$V"
git push -q origin HEAD "v$V"
gh release create "v$V" "$DMG" -R Mansfera/etherwallpapers --verify-tag --title "Ether Wallpapers $V" \
  --notes "Install: \`brew install --cask mansfera/tap/ether-wallpapers\`, or open the DMG and drag Ether Wallpapers to Applications. Needs an Apple silicon Mac with macOS 15 or later.

The app is not notarized. If you install from the DMG, macOS blocks the first launch: open it once, then choose **Open Anyway** in System Settings → Privacy & Security."

TAP=build/tap
rm -rf "$TAP"
gh repo clone Mansfera/homebrew-tap "$TAP" -- -q
sed -e "s/__VERSION__/$V/" -e "s/__SHA256__/$SHA/" Homebrew/ether-wallpapers.rb > "$TAP/Casks/ether-wallpapers.rb"
git -C "$TAP" add Casks/ether-wallpapers.rb
git -C "$TAP" commit -q -m "ether-wallpapers $V"
git -C "$TAP" push -q
rm -rf "$TAP"
echo "Released $V: brew install --cask mansfera/tap/ether-wallpapers"
