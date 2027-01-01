import AerialKit
import AppKit
import AVFoundation
import Observation
import ServiceManagement
import UniformTypeIdentifiers

struct WallpaperItem: Codable, Identifiable, Hashable {
    let id: UUID
    var name: String
    var sourceFileName: String
    var addedAt: Date
    /// The lock screen version has finished converting.
    var aerialReady: Bool
}

enum ConversionState: Equatable {
    case waiting
    case converting(Double)
    case failed(String)
}

struct Banner: Identifiable, Equatable {
    enum Kind { case info, error }
    enum Action { case openWallpaperSettings }

    let id = UUID()
    var kind: Kind
    var text: String
    var action: Action?
}

private struct SavedState: Codable {
    var items: [WallpaperItem] = []
    var activeID: UUID?
    var slotID: String?
    var playOnDesktop = true
    /// Aerial id → wallpaper currently installed in it.
    var installed: [String: UUID] = [:]
}

private final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    @ObservationIgnored var openLibraryWindow: (() -> Void)?

    func showLibrary() {
        openLibraryWindow?()
        NSApp.activate()
    }

    private(set) var items: [WallpaperItem] = []
    private(set) var conversions: [UUID: ConversionState] = [:]
    private(set) var activeID: UUID?
    private(set) var slots: [AerialSlot] = []
    private(set) var installed: [String: UUID] = [:]
    var banner: Banner?

    var slotID: String? {
        didSet { save() }
    }

    var playOnDesktop = true {
        didSet {
            desktop.isEnabled = playOnDesktop
            save()
        }
    }

    var openAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                banner = Banner(kind: .error, text: "Couldn't change Open at Login: \(error.localizedDescription)")
            }
        }
    }

    var activeItem: WallpaperItem? { items.first { $0.id == activeID } }
    var selectedSlot: AerialSlot? { slots.first { $0.id == slotID } }

    @ObservationIgnored let desktop = DesktopVideoController()
    @ObservationIgnored private var queue: [UUID] = []
    @ObservationIgnored private var isConverting = false
    @ObservationIgnored private var cancelFlags: [UUID: CancelFlag] = [:]
    @ObservationIgnored private var pendingLockScreen: UUID?
    @ObservationIgnored private var isLoading = true

    // MARK: Paths

    static let supportFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appending(path: "com.mansfera.etherwallpapers")
    private static let libraryFolder = supportFolder.appending(path: "Library")
    private static let backupFolder = supportFolder.appending(path: "Backups")
    private static let stateFile = supportFolder.appending(path: "state.json")

    func folder(for item: WallpaperItem) -> URL { Self.libraryFolder.appending(path: item.id.uuidString) }
    func sourceURL(for item: WallpaperItem) -> URL { folder(for: item).appending(path: item.sourceFileName) }
    func aerialURL(for item: WallpaperItem) -> URL { folder(for: item).appending(path: "aerial.mov") }
    func thumbnailURL(for item: WallpaperItem) -> URL { folder(for: item).appending(path: "thumbnail.jpg") }
    func backupURL(for slot: AerialSlot) -> URL { Self.backupFolder.appending(path: "\(slot.id).mov") }

    // MARK: Lifecycle

    init() {
        load()
        refreshSlots()
        for item in items where !item.aerialReady { enqueue(item.id) }
        desktop.isEnabled = playOnDesktop
        if let item = activeItem { desktop.play(sourceURL(for: item)) }
        isLoading = false
    }

    func refreshSlots() {
        slots = AerialStore.downloadedSlots()
        if slotID == nil || !slots.contains(where: { $0.id == slotID }) {
            let current = AerialStore.currentDesktopAerialID()
            slotID = slots.first { $0.id == current }?.id ?? slots.first?.id
        }
    }

    // MARK: Import

    static let videoTypes: [UTType] = [.movie]

    func importVideos(_ urls: [URL]) {
        let fm = FileManager.default
        var added: [WallpaperItem] = []
        for url in urls {
            guard let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .movie) else { continue }
            let item = WallpaperItem(
                id: UUID(), name: url.deletingPathExtension().lastPathComponent,
                sourceFileName: "source.\(url.pathExtension.lowercased())", addedAt: .now, aerialReady: false)
            do {
                try fm.createDirectory(at: folder(for: item), withIntermediateDirectories: true)
                try fm.copyItem(at: url, to: sourceURL(for: item))
            } catch {
                banner = Banner(kind: .error, text: "Couldn't add \(url.lastPathComponent): \(error.localizedDescription)")
                continue
            }
            added.append(item)
        }
        guard !added.isEmpty else {
            if banner == nil { banner = Banner(kind: .error, text: "Those files aren't videos. Add MP4 or MOV files.") }
            return
        }
        items.append(contentsOf: added)
        save()
        for item in added {
            makeThumbnail(for: item)
            enqueue(item.id)
        }
        if activeID == nil, let first = added.first { setWallpaper(first) }
    }

    private func makeThumbnail(for item: WallpaperItem) {
        let source = sourceURL(for: item)
        let target = thumbnailURL(for: item)
        Task {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: source))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 640, height: 360)
            guard let (image, _) = try? await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600)),
                  let data = NSBitmapImageRep(cgImage: image)
                    .representation(using: .jpeg, properties: [.compressionFactor: 0.8])
            else { return }
            try? data.write(to: target)
            thumbnailVersion += 1
        }
    }

    /// Bumped when a thumbnail is written so cards reload it.
    private(set) var thumbnailVersion = 0

    // MARK: Conversion queue

    private func enqueue(_ id: UUID) {
        guard !queue.contains(id) else { return }
        queue.append(id)
        conversions[id] = .waiting
        convertNext()
    }

    private func convertNext() {
        guard !isConverting, let id = queue.first, let item = items.first(where: { $0.id == id }) else { return }
        isConverting = true
        let flag = CancelFlag()
        cancelFlags[id] = flag
        conversions[id] = .converting(0)

        let source = sourceURL(for: item)
        let output = aerialURL(for: item)
        let partial = folder(for: item).appending(path: "aerial.partial.mov")
        Task.detached(priority: .utility) { [weak self] in
            var failure: Error?
            do {
                try AerialEncoder.encode(
                    input: source, output: partial,
                    progress: { fraction in
                        Task { @MainActor in
                            if case .converting = self?.conversions[id] { self?.conversions[id] = .converting(fraction) }
                        }
                    },
                    isCancelled: { flag.isSet })
                try? FileManager.default.removeItem(at: output)
                try FileManager.default.moveItem(at: partial, to: output)
            } catch {
                failure = error
            }
            await self?.conversionFinished(id, error: failure)
        }
    }

    private func conversionFinished(_ id: UUID, error: Error?) {
        isConverting = false
        queue.removeAll { $0 == id }
        cancelFlags[id] = nil
        if let index = items.firstIndex(where: { $0.id == id }) {
            if let error {
                if case AerialEncoder.EncodeError.cancelled = error {} else {
                    conversions[id] = .failed(error.localizedDescription)
                }
            } else {
                items[index].aerialReady = true
                conversions[id] = nil
                save()
                if pendingLockScreen == id, activeID == id {
                    pendingLockScreen = nil
                    installOnLockScreen(items[index])
                }
            }
        }
        convertNext()
    }

    func retryConversion(_ item: WallpaperItem) {
        conversions[item.id] = nil
        enqueue(item.id)
    }

    // MARK: Wallpaper

    func setWallpaper(_ item: WallpaperItem) {
        activeID = item.id
        save()
        desktop.play(sourceURL(for: item))
        if item.aerialReady {
            installOnLockScreen(item)
        } else {
            pendingLockScreen = item.id
            banner = Banner(
                kind: .info,
                text: "\(item.name) is on the desktop now. The lock screen switches to it when conversion finishes.")
        }
    }

    func installOnLockScreen(_ item: WallpaperItem) {
        refreshSlots()
        guard let slot = selectedSlot else {
            banner = Banner(
                kind: .error,
                text: "No Apple aerial is downloaded yet. Choose any aerial in Wallpaper settings, then try again.",
                action: .openWallpaperSettings)
            return
        }
        do {
            try backUpIfNeeded(slot)
            try AerialStore.install(aerialURL(for: item), into: slot)
            installed[slot.id] = item.id
            save()
            if AerialStore.usesUserFolder, AerialStore.currentDesktopAerialID() != slot.id {
                try AerialStore.select(slot, backup: Self.backupFolder.appending(path: "Index.plist"))
            }
            if AerialStore.currentDesktopAerialID() == slot.id {
                banner = nil
            } else {
                banner = Banner(
                    kind: .info,
                    text: "\(item.name) is installed in the “\(slot.name)” aerial. Choose \(slot.name) in Wallpaper settings to see it on the lock screen.",
                    action: .openWallpaperSettings)
            }
        } catch AerialStore.InstallError.cancelled {
            banner = Banner(kind: .info, text: "The lock screen wasn't changed because authentication was cancelled.")
        } catch {
            banner = Banner(kind: .error, text: "Couldn't update the lock screen: \(error.localizedDescription)")
        }
    }

    /// Keeps Apple's original video the first time a slot is replaced.
    private func backUpIfNeeded(_ slot: AerialSlot) throws {
        let backup = backupURL(for: slot)
        let fm = FileManager.default
        guard installed[slot.id] == nil, !fm.fileExists(atPath: backup.path) else { return }
        try fm.createDirectory(at: Self.backupFolder, withIntermediateDirectories: true)
        try fm.copyItem(at: slot.fileURL, to: backup)
    }

    var canRestoreSelectedSlot: Bool {
        guard let slot = selectedSlot else { return false }
        return installed[slot.id] != nil && FileManager.default.fileExists(atPath: backupURL(for: slot).path)
    }

    func restoreAppleVideo() {
        guard let slot = selectedSlot else { return }
        do {
            try AerialStore.install(backupURL(for: slot), into: slot)
            installed[slot.id] = nil
            save()
            banner = Banner(kind: .info, text: "Apple's \(slot.name) video is back.")
        } catch AerialStore.InstallError.cancelled {
        } catch {
            banner = Banner(kind: .error, text: "Couldn't restore \(slot.name): \(error.localizedDescription)")
        }
    }

    // MARK: Library

    func rename(_ item: WallpaperItem, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = items.firstIndex(of: item) else { return }
        items[index].name = trimmed
        save()
    }

    func delete(_ item: WallpaperItem) {
        cancelFlags[item.id]?.set()
        if !(queue.first == item.id && isConverting) { queue.removeAll { $0 == item.id } }
        conversions[item.id] = nil
        items.removeAll { $0.id == item.id }
        if activeID == item.id {
            activeID = nil
            desktop.play(nil)
        }
        save()
        try? FileManager.default.removeItem(at: folder(for: item))
    }

    func revealInFinder(_ item: WallpaperItem) {
        NSWorkspace.shared.activateFileViewerSelecting([sourceURL(for: item)])
    }

    // MARK: Persistence

    private func load() {
        guard let data = try? Data(contentsOf: Self.stateFile),
              let state = try? JSONDecoder().decode(SavedState.self, from: data)
        else { return }
        items = state.items.filter { FileManager.default.fileExists(atPath: sourceURL(for: $0).path) }
        activeID = state.activeID
        slotID = state.slotID
        playOnDesktop = state.playOnDesktop
        installed = state.installed
    }

    private func save() {
        guard !isLoading else { return }
        let state = SavedState(
            items: items, activeID: activeID, slotID: slotID, playOnDesktop: playOnDesktop, installed: installed)
        do {
            try FileManager.default.createDirectory(at: Self.supportFolder, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(state).write(to: Self.stateFile, options: .atomic)
        } catch {
            banner = Banner(kind: .error, text: "Couldn't save the library: \(error.localizedDescription)")
        }
    }
}
