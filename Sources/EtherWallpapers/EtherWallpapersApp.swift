import AerialKit
import AppKit
import SwiftUI

/// Opening the app again (Finder, Spotlight, Dock) while it runs shows the library.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        MainActor.assumeIsolated { AppModel.shared.showLibrary() }
        return true
    }

    /// Videos dropped on the app icon or opened with it go into the library.
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            AppModel.shared.importVideos(urls)
            AppModel.shared.showLibrary()
        }
    }
}

@main
struct EtherWallpapersApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel.shared

    var body: some Scene {
        Window("Ether Wallpapers", id: "library") {
            LibraryView()
                .environment(model)
        }
        .defaultSize(width: 780, height: 540)
        // Opens by itself only until there's something in the library; later launches
        // (for example at login) stay in the menu bar.
        .defaultLaunchBehavior(model.items.isEmpty ? .presented : .suppressed)

        MenuBarExtra {
            MenuBarContent()
                .environment(model)
        } label: {
            MenuBarIcon()
                .environment(model)
        }
    }
}

/// The status item is always on screen, so it hands SwiftUI's window opener to the model.
struct MenuBarIcon: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(systemName: "play.rectangle.on.rectangle")
            .accessibilityLabel("Ether Wallpapers")
            .onAppear {
                model.openLibraryWindow = { openWindow(id: "library") }
            }
    }
}

struct MenuBarContent: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model

        if let item = model.activeItem {
            Text(item.name)
        } else {
            Text("No wallpaper chosen")
        }
        Toggle("Play on Desktop", isOn: $model.playOnDesktop)

        Divider()

        Button("Open Library…") {
            model.showLibrary()
        }
        .keyboardShortcut("l")
        Button("Wallpaper Settings…") {
            AerialStore.openWallpaperSettings()
        }
        Toggle("Open at Login", isOn: $model.openAtLogin)

        Divider()

        Button("Quit Ether Wallpapers") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}
