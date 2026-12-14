# Ether Wallpapers

A menu bar app for macOS 15 that puts your own videos on the lock screen and keeps them playing on the desktop, using the system's aerial wallpaper instead of drawing over everything.

## How it works

**Lock screen.** macOS plays aerials from `/Library/Application Support/com.apple.idleassetsd/Customer/4KSDR240FPS/<id>.mov`. Ether Wallpapers converts your video into the same format and copies it over one aerial (the "slot"), which asks for an administrator password. Choose that aerial in System Settings → Wallpaper and the lock screen plays your video.

A replacement must match Apple's files closely, or the desktop goes black or gray after unlock (the wallpaper logs `WallpaperVideoCore.VideoSampleReadingErrors Code=4` while slowing the video down):

- HEVC Main 10 at 239.76 fps, with HEVC **temporal layers** (`tscl`/`tsas` sample groups and `sdtp`). macOS uses them to drop frames as it slows the aerial to a stop. ffmpeg can't write them, so `AerialKit` drives VideoToolbox directly.
- About the original's length (222 s by default). The source is looped to fill it.

Apple's original is backed up to `~/Library/Application Support/com.mansfera.etherwallpapers/Backups/` the first time a slot is replaced, and **More → Restore Apple's Video** puts it back. A macOS update or an aerial refresh can restore Apple's video on its own; choose your wallpaper again to reinstall it.

**Desktop.** After unlock, macOS stops the aerial on a still frame. The app keeps the video moving with a borderless window at the desktop level on every screen, behind the desktop icons. It fades in once the unlock animation is done, and pauses while locked, asleep or covered by a full-screen app.

## Using it

- Drop videos into the library window, use **+**, or drop them on the app icon.
- The desktop plays a video right away. Conversion for the lock screen takes about 10 minutes for a 4K video.
- Double-click a video, or use **Set as Wallpaper**, to use it.
- The menu bar icon turns desktop playback on or off and sets Open at Login.

## Building

```bash
./scripts/build-app.sh
```

This builds `build/Ether Wallpapers.app` and the `build/aerial-encode` command-line converter. `--install` also copies the app to `/Applications`.

```bash
build/aerial-encode input.mp4 output.mov [seconds] [bitrate]
```

## Layout

- `Sources/AerialKit`: the converter (`AerialEncoder`) and aerial slot handling (`AerialStore`).
- `Sources/EtherWallpapers`: the SwiftUI menu bar app.
- `Sources/aerial-encode`: the converter as a command-line tool.

Library data lives in `~/Library/Application Support/com.mansfera.etherwallpapers/`.
