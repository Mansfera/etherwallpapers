import AppKit
import Foundation

/// An Apple aerial downloaded on this Mac whose video file can be replaced.
public struct AerialSlot: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let fileURL: URL
}

public enum AerialStore {
    /// Where macOS 15 keeps aerials. It belongs to root.
    static let customerFolder = URL(fileURLWithPath: "/Library/Application Support/com.apple.idleassetsd/Customer")
    static let wallpaperFolder = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Application Support/com.apple.wallpaper")
    /// Where newer versions of macOS keep aerials. It belongs to the user.
    static let userVideoFolder = wallpaperFolder.appending(path: "aerials/videos")

    /// Whether this macOS plays aerials from the user's own folder.
    public static let usesUserFolder = FileManager.default.fileExists(atPath: userVideoFolder.path)

    /// The folder macOS plays desktop and lock screen aerials from.
    public static var videoFolder: URL {
        usesUserFolder ? userVideoFolder : customerFolder.appending(path: "4KSDR240FPS")
    }

    public static var wallpaperIndex: URL { wallpaperFolder.appending(path: "Store/Index.plist") }

    /// Apple's aerial lists, newest first. The last one is built into macOS.
    private static let manifests = [
        wallpaperFolder.appending(path: "aerials/manifest/entries.json"),
        customerFolder.appending(path: "entries.json"),
        URL(fileURLWithPath: "/System/Library/ExtensionKit/Extensions/WallpaperAerialsExtension.appex/Contents/Resources/entries.json"),
    ]

    /// Aerials whose video is downloaded, named as in Wallpaper settings.
    public static func downloadedSlots() -> [AerialSlot] {
        let names = aerialNames()
        let files = (try? FileManager.default.contentsOfDirectory(
            at: videoFolder, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension.lowercased() == "mov" }
            .map { url in
                let id = url.deletingPathExtension().lastPathComponent
                return AerialSlot(id: id, name: names[id] ?? id, fileURL: url)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func aerialNames() -> [String: String] {
        var names: [String: String] = [:]
        for manifest in manifests {
            guard let data = try? Data(contentsOf: manifest),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let assets = json["assets"] as? [[String: Any]]
            else { continue }
            for asset in assets {
                if let id = asset["id"] as? String, names[id] == nil, let label = asset["accessibilityLabel"] as? String {
                    names[id] = label
                }
            }
        }
        return names
    }

    /// The aerial most recently chosen as a desktop wallpaper, if any.
    public static func currentDesktopAerialID() -> String? {
        guard let data = try? Data(contentsOf: wallpaperIndex),
              let root = try? PropertyListSerialization.propertyList(from: data, format: nil)
        else { return nil }

        var best: (date: Date, id: String)?
        func visit(_ node: Any) {
            if let dict = node as? [String: Any] {
                // "Linked" is one choice for both the desktop and the screen saver.
                if let desktop = (dict["Desktop"] ?? dict["Linked"]) as? [String: Any],
                   let content = desktop["Content"] as? [String: Any],
                   let choice = (content["Choices"] as? [[String: Any]])?.first,
                   choice["Provider"] as? String == "com.apple.wallpaper.choice.aerials",
                   let config = choice["Configuration"] as? Data,
                   let configDict = try? PropertyListSerialization.propertyList(from: config, format: nil) as? [String: Any],
                   let id = configDict["assetID"] as? String {
                    let date = desktop["LastSet"] as? Date ?? .distantPast
                    if best == nil || date > best!.date { best = (date, id) }
                }
                dict.values.forEach(visit)
            } else if let array = node as? [Any] {
                array.forEach(visit)
            }
        }
        visit(root)
        return best?.id
    }

    public enum InstallError: LocalizedError {
        case cancelled
        case failed(String)

        public var errorDescription: String? {
            switch self {
            case .cancelled: "Authentication was cancelled."
            case .failed(let message): message
            }
        }
    }

    /// Puts `video` in place of the aerial's file and restarts the wallpaper so it reloads.
    /// On macOS 15 the aerial folder belongs to root, so macOS asks for an administrator.
    /// Uses NSAppleScript, so call it on the main thread.
    public static func install(_ video: URL, into slot: AerialSlot) throws {
        if usesUserFolder {
            try replaceFile(of: slot, with: video)
            restartWallpaper()
            return
        }
        let source = shellQuoted(video.path)
        let target = shellQuoted(slot.fileURL.path)
        try runAsAdministrator(
            "/bin/cp -f \(source) \(target) && /usr/sbin/chown root:wheel \(target) && /bin/chmod 644 \(target); "
                + "/usr/bin/killall WallpaperAgent || true",
            prompt: "Ether Wallpapers wants to put your video on the lock screen.")
    }

    /// Swaps the file in one step, so a wallpaper that's playing the old one isn't disturbed.
    private static func replaceFile(of slot: AerialSlot, with video: URL) throws {
        let fm = FileManager.default
        let folder = try fm.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: slot.fileURL, create: true)
        defer { try? fm.removeItem(at: folder) }
        let copy = folder.appending(path: slot.fileURL.lastPathComponent)
        try fm.copyItem(at: video, to: copy)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copy.path)
        // macOS notes where it downloaded an aerial from and which version it has.
        for name in ["LastETag", "SourceURL"] {
            let size = getxattr(slot.fileURL.path, name, nil, 0, 0, 0)
            guard size > 0 else { continue }
            var value = [UInt8](repeating: 0, count: size)
            guard getxattr(slot.fileURL.path, name, &value, size, 0, 0) == size else { continue }
            setxattr(copy.path, name, value, size, 0, 0)
        }
        guard rename(copy.path, slot.fileURL.path) == 0 else {
            throw InstallError.failed(String(cString: strerror(errno)))
        }
    }

    /// Chooses the aerial as the wallpaper of every display and Space, like picking it in
    /// Wallpaper settings. Only for the settings format that comes with `usesUserFolder`.
    /// `backup` receives the current settings unless it exists already.
    public static func select(_ slot: AerialSlot, backup: URL) throws {
        let fm = FileManager.default
        let data = try Data(contentsOf: wallpaperIndex)
        guard let root = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              root["AllSpacesAndDisplays"] != nil
        else { throw InstallError.failed("The wallpaper settings have an unknown format.") }
        if !fm.fileExists(atPath: backup.path) {
            try fm.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: backup)
        }

        let configuration = try PropertyListSerialization.data(
            fromPropertyList: ["assetID": slot.id], format: .binary, options: 0)
        let choice: [String: Any] = [
            "Provider": "com.apple.wallpaper.choice.aerials", "Files": [Any](), "Configuration": configuration,
        ]
        let entry: [String: Any] = [
            "Type": "linked",
            "Linked": [
                "Content": ["Choices": [choice], "EncodedOptionValues": "$null", "Shuffle": "$null"] as [String: Any],
                "LastSet": Date.now, "LastUse": Date.now,
            ] as [String: Any],
        ]
        func replaced(_ node: Any) -> Any {
            guard let dict = node as? [String: Any] else { return node }
            if dict["Linked"] != nil || dict["Desktop"] != nil || dict["Idle"] != nil { return entry }
            return dict.mapValues(replaced)
        }
        try PropertyListSerialization.data(fromPropertyList: replaced(root), format: .binary, options: 0)
            .write(to: wallpaperIndex, options: .atomic)
        restartWallpaper()
    }

    /// macOS starts the wallpaper again right away.
    private static func restartWallpaper() {
        let killall = Process()
        killall.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        killall.arguments = ["WallpaperAgent"]
        killall.standardError = FileHandle.nullDevice
        try? killall.run()
        killall.waitUntilExit()
    }

    static func runAsAdministrator(_ command: String, prompt: String) throws {
        func escaped(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        }
        let source = "do shell script \"\(escaped(command))\" with prompt \"\(escaped(prompt))\" with administrator privileges"
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error {
            if error[NSAppleScript.errorNumber] as? Int == -128 { throw InstallError.cancelled }
            throw InstallError.failed(error[NSAppleScript.errorMessage] as? String ?? "Couldn't replace the aerial video.")
        }
    }

    static func shellQuoted(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Opens System Settings → Wallpaper.
    @MainActor
    public static func openWallpaperSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}
