import AppKit
import AVFoundation

/// Plays a video behind the desktop icons on every screen while the Mac is unlocked.
///
/// macOS stops an aerial on a still frame after unlock. This window sits at the
/// desktop level above it and fades in once the unlock animation has finished, so the
/// still frame hands over to the moving video. It pauses while locked, asleep, or
/// fully covered (for example by a full-screen app) to save power.
@MainActor
final class DesktopVideoController {
    var isEnabled = true {
        didSet { if isEnabled != oldValue { refresh() } }
    }

    private(set) var videoURL: URL?
    private let player = AVQueuePlayer()
    private var looper: AVPlayerLooper?
    private var windows: [NSWindow] = []
    private var isLocked = false
    private var isAsleep = false
    private var observers: [NSObjectProtocol] = []

    init() {
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        observe()
    }

    func play(_ url: URL?) {
        guard url != videoURL else { return }
        videoURL = url
        looper?.disableLooping()
        looper = nil
        player.removeAllItems()
        if let url {
            looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        }
        refresh()
    }

    private func refresh() {
        if isEnabled, videoURL != nil {
            if windows.isEmpty { buildWindows() }
        } else {
            tearDownWindows()
        }
        updatePlayback()
    }

    private func updatePlayback() {
        let visible = windows.contains { $0.occlusionState.contains(.visible) }
        if !windows.isEmpty, !isLocked, !isAsleep, visible {
            player.play()
        } else {
            player.pause()
        }
    }

    // MARK: Windows

    private func buildWindows() {
        tearDownWindows()
        for screen in NSScreen.screens {
            let window = NSWindow(
                contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.level = NSWindow.Level(Int(CGWindowLevelForKey(.desktopWindow)))
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
            window.ignoresMouseEvents = true
            window.isOpaque = true
            window.hasShadow = false
            window.backgroundColor = .black
            window.isReleasedWhenClosed = false
            window.animationBehavior = .none

            let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.wantsLayer = true
            let layer = AVPlayerLayer(player: player)
            layer.videoGravity = .resizeAspectFill
            layer.backgroundColor = NSColor.black.cgColor
            view.layer = layer
            window.contentView = view

            window.setFrame(screen.frame, display: false)
            window.alphaValue = 0
            window.orderFront(nil)
            windows.append(window)
        }
        fadeIn(after: 0)
    }

    private func tearDownWindows() {
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
    }

    private func fadeIn(after delay: TimeInterval) {
        let targets = windows
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 1.0
                targets.forEach { $0.animator().alphaValue = 1 }
            }
        }
    }

    // MARK: System events

    private func observe() {
        let distributed = DistributedNotificationCenter.default()
        observers.append(distributed.addObserver(
            forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.screenLocked() }
        })
        observers.append(distributed.addObserver(
            forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.screenUnlocked() }
        })

        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isAsleep = true
                    self?.updatePlayback()
                }
            })
        }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isAsleep = false
                    self?.updatePlayback()
                }
            })
        }

        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.windows.isEmpty else { return }
                self.buildWindows()
                self.updatePlayback()
            }
        })
        observers.append(center.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let window = note.object as? NSWindow, self.windows.contains(window) else { return }
                self.updatePlayback()
            }
        })
    }

    private func screenLocked() {
        isLocked = true
        // Hide now, so after unlock the aerial's slow-down shows before the video fades in.
        windows.forEach { $0.alphaValue = 0 }
        updatePlayback()
    }

    private func screenUnlocked() {
        isLocked = false
        updatePlayback()
        fadeIn(after: 1.2)
    }
}
