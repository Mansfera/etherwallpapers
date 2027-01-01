# Homebrew cask for Ether Wallpapers. scripts/release.sh fills in the version and checksum
# and pushes the result to the tap repository as Casks/ether-wallpapers.rb.
cask "ether-wallpapers" do
  version "__VERSION__"
  sha256 "__SHA256__"

  url "https://github.com/Mansfera/etherwallpapers/releases/download/v#{version}/Ether-Wallpapers-#{version}.dmg"
  name "Ether Wallpapers"
  desc "Plays your own videos on the lock screen and desktop"
  homepage "https://github.com/Mansfera/etherwallpapers"

  depends_on arch: :arm64
  depends_on macos: :sequoia

  app "Ether Wallpapers.app"

  # Ether Wallpapers is ad-hoc signed, not notarized, so macOS would refuse to open a quarantined
  # download. Clearing the quarantine flag is what "Open Anyway" does.
  postflight_steps do
    run "/usr/bin/xattr", args: ["-dr", "com.apple.quarantine", "{{appdir}}/Ether Wallpapers.app"]
  end

  uninstall quit: "com.mansfera.etherwallpapers"

  zap trash: [
    "~/Library/Application Support/com.mansfera.etherwallpapers",
    "~/Library/Preferences/com.mansfera.etherwallpapers.plist",
  ]
end
