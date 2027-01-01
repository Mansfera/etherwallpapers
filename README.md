# Ether Wallpapers

A menu bar app for macOS 15 and later that puts your own videos on the lock screen and keeps them playing on the desktop, using the system's aerial wallpaper instead of drawing over everything.

## Install

```bash
brew install --cask mansfera/tap/ether-wallpapers
```

Or open the DMG from the [latest release](https://github.com/Mansfera/etherwallpapers/releases/latest) and drag the app to Applications. The app is not notarized, so macOS blocks the first launch from a DMG: open it once, then choose **Open Anyway** in System Settings → Privacy & Security. It needs an Apple silicon Mac.

## How it works

**Lock screen.** Ether Wallpapers converts your video into the format of Apple's aerials and puts it in place of one aerial (the "slot"). Where that is depends on macOS:

| | Aerial files | Installing |
|---|---|---|
| Newer versions (tested on macOS 27) | `~/Library/Application Support/com.apple.wallpaper/aerials/videos/<id>.mov` | No password. The app also chooses the aerial as the wallpaper of every display and Space. |
| macOS 15 | `/Library/Application Support/com.apple.idleassetsd/Customer/4KSDR240FPS/<id>.mov` | Asks for an administrator password. Choose the aerial in System Settings → Wallpaper yourself. |

The app uses the first layout when that folder exists. At least one aerial has to be downloaded.

A replacement must match Apple's files closely, or the desktop goes black or gray after unlock (the wallpaper logs `WallpaperVideoCore.VideoSampleReadingErrors Code=4` while slowing the video down):

- HEVC Main 10 at 240 fps (239.76 on macOS 15), with HEVC **temporal layers** (`tscl`/`tsas` sample groups and `sdtp`). macOS uses them to drop frames as it slows the aerial to a stop. ffmpeg can't write them, so `AerialKit` drives VideoToolbox directly.
- About the original's length (300 s, or 222 s on macOS 15). A shorter video is encoded once and its samples are repeated a whole number of times, so the loop has no visible cut. A longer one is trimmed.

Apple's original is backed up to `~/Library/Application Support/com.mansfera.etherwallpapers/Backups/` the first time a slot is replaced, and **More → Restore Apple's Video** puts it back. The wallpaper settings from before the app first changed them are kept there too, as `Index.plist`. A macOS update or an aerial refresh can restore Apple's video on its own; choose your wallpaper again to reinstall it.

**Desktop.** After unlock, macOS stops the aerial on a still frame. The app keeps the video moving with a borderless window at the desktop level on every screen, behind the desktop icons. It fades in once the unlock animation is done, and pauses while locked, asleep or covered by a full-screen app.

## Using it

- Drop videos into the library window, use **+**, or drop them on the app icon.
- The desktop plays a video right away. Conversion for the lock screen takes a few minutes for a 4K video, depending on its length.
- Double-click a video, or use **Set as Wallpaper**, to use it.
- The menu bar icon turns desktop playback on or off and sets Open at Login.

## Building

```bash
./scripts/build-app.sh
```

The Command Line Tools are enough; Xcode isn't needed. This builds `build/Ether Wallpapers.app` and the `build/aerial-encode` command-line converter. `--install` also copies the app to `/Applications`.

```bash
build/aerial-encode input.mp4 output.mov [seconds] [bitrate]
```

`scripts/release.sh <version>` builds a DMG, publishes it as a GitHub release and updates the Homebrew cask.

## Layout

- `Sources/AerialKit`: the converter (`AerialEncoder`) and aerial slot handling (`AerialStore`).
- `Sources/EtherWallpapers`: the SwiftUI menu bar app.
- `Sources/aerial-encode`: the converter as a command-line tool.

Library data lives in `~/Library/Application Support/com.mansfera.etherwallpapers/`.
