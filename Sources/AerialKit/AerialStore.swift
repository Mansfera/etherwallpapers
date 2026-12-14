import AppKit
import Foundation

/// An Apple aerial downloaded on this Mac whose video file can be replaced.
public struct AerialSlot: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let fileURL: URL
}

public enum AerialStore {
    public static let customerFolder = URL(fileURLWithPath: "/Library/Application Support/com.apple.idleassetsd/Customer")
    /// The folder macOS 15 plays desktop and lock screen aerials from.
    public static let videoFolder = customerFolder.appending(path: "4KSDR240FPS")

    public static var wallpaperIndex: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/com.apple.wallpaper/Store/Index.plist")
    }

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
        guard let data = try? Data(contentsOf: customerFolder.appending(path: "entries.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let assets = json["assets"] as? [[String: Any]]
        else { return [:] }
        var names: [String: String] = [:]
        for asset in assets {
            if let id = asset["id"] as? String, let label = asset["accessibilityLabel"] as? String {
                names[id] = label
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
                if let desktop = dict["Desktop"] as? [String: Any],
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

    /// Copies `video` over the aerial's file and restarts the wallpaper so it reloads.
    /// The aerial folder belongs to root, so macOS asks for an administrator.
    /// Uses NSAppleScript, so call it on the main thread.
    public static func install(_ video: URL, into slot: AerialSlot) throws {
        let source = shellQuoted(video.path)
        let target = shellQuoted(slot.fileURL.path)
        try runAsAdministrator(
            "/bin/cp -f \(source) \(target) && /usr/sbin/chown root:wheel \(target) && /bin/chmod 644 \(target); "
                + "/usr/bin/killall WallpaperAgent || true",
            prompt: "Ether Wallpapers wants to put your video on the lock screen.")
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
