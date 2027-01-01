import AerialKit
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @ViewState private var isChoosingFiles = false
    @ViewState private var isDropTargeted = false

    var body: some View {
        @Bindable var model = model

        VStack(spacing: 0) {
            if let banner = model.banner {
                BannerView(banner: banner)
            }
            if model.items.isEmpty {
                EmptyLibraryView(isDropTargeted: isDropTargeted) { isChoosingFiles = true }
            } else {
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 220, maximum: 320), spacing: 18, alignment: .top)],
                        spacing: 22
                    ) {
                        ForEach(model.items) { item in
                            WallpaperCard(item: item)
                        }
                    }
                    .padding(20)
                }
                .overlay {
                    if isDropTargeted {
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(Color.accentColor, lineWidth: 3)
                            .padding(6)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
        .frame(minWidth: 560, minHeight: 380)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Menu {
                    Picker("Aerial", selection: $model.slotID) {
                        ForEach(model.slots) { slot in
                            Text(slot.name).tag(Optional(slot.id))
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Text("Lock screen: \(model.selectedSlot?.name ?? "no aerial downloaded")")
                }
                .help("Your video replaces this Apple aerial. Choose the same aerial in Wallpaper settings.")
                .disabled(model.slots.isEmpty)
            }
            ToolbarItem {
                Toggle(isOn: $model.playOnDesktop) {
                    Label("Play on Desktop", systemImage: "play.desktopcomputer")
                }
                .help("Keep the video playing on the desktop after you unlock")
            }
            ToolbarItem {
                Menu {
                    Button("Restore Apple’s Video in This Aerial") { model.restoreAppleVideo() }
                        .disabled(!model.canRestoreSelectedSlot)
                    Button("Wallpaper Settings…") { AerialStore.openWallpaperSettings() }
                    Button("Refresh Aerial List") { model.refreshSlots() }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    isChoosingFiles = true
                } label: {
                    Label("Add Videos", systemImage: "plus")
                }
                .help("Add videos")
            }
        }
        .fileImporter(isPresented: $isChoosingFiles, allowedContentTypes: AppModel.videoTypes, allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { model.importVideos(urls) }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            loadURLs(from: providers) { model.importVideos($0) }
            return true
        }
        .onAppear { model.refreshSlots() }
    }

    private func loadURLs(from providers: [NSItemProvider], completion: @escaping @MainActor ([URL]) -> Void) {
        var urls: [URL] = []
        let group = DispatchGroup()
        let lock = NSLock()
        for provider in providers {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url { lock.withLock { urls.append(url) } }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            MainActor.assumeIsolated { completion(urls) }
        }
    }
}

// MARK: - Card

private struct WallpaperCard: View {
    @Environment(AppModel.self) private var model
    let item: WallpaperItem
    @ViewState private var isHovering = false
    @ViewState private var isRenaming = false
    @ViewState private var newName = ""

    private var isActive: Bool { model.activeID == item.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            thumbnail
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                status
            }
            .padding(.horizontal, 2)
        }
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture(count: 2) { model.setWallpaper(item) }
        .contextMenu {
            Button("Set as Wallpaper") { model.setWallpaper(item) }
                .disabled(isActive && item.aerialReady && model.installed[model.slotID ?? ""] == item.id)
            if case .failed = model.conversions[item.id] {
                Button("Try Converting Again") { model.retryConversion(item) }
            }
            Button("Rename…") {
                newName = item.name
                isRenaming = true
            }
            Button("Show in Finder") { model.revealInFinder(item) }
            Divider()
            Button("Delete", role: .destructive) { model.delete(item) }
        }
        .alert("Rename Wallpaper", isPresented: $isRenaming) {
            TextField("Name", text: $newName)
            Button("Rename") { model.rename(item, to: newName) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var thumbnail: some View {
        ZStack(alignment: .bottomTrailing) {
            Thumbnail(url: model.thumbnailURL(for: item), version: model.thumbnailVersion)
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(isActive ? Color.accentColor : Color.primary.opacity(0.08),
                                      lineWidth: isActive ? 3 : 1)
                }

            if isHovering && !isActive {
                Button("Set as Wallpaper") { model.setWallpaper(item) }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .padding(8)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: isHovering)
    }

    @ViewBuilder
    private var status: some View {
        switch model.conversions[item.id] {
        case .converting(let fraction):
            HStack(spacing: 8) {
                Text("Converting \(Int(fraction * 100))%")
                    .monospacedDigit()
                    .fixedSize()
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                    .controlSize(.small)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .help("Converting for the lock screen. The desktop can already play it.")
        case .waiting:
            Text("Waiting to convert")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .failed(let message):
            Text("Conversion failed: \(message)")
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(2)
                .help(message)
        case nil:
            Text(readyText)
                .font(.caption)
                .foregroundStyle(isActive ? Color.accentColor : .secondary)
        }
    }

    private var readyText: String {
        guard isActive else { return "Ready" }
        let onLockScreen = model.installed.values.contains(item.id)
        switch (onLockScreen, model.playOnDesktop) {
        case (true, true): return "On the lock screen and desktop"
        case (true, false): return "On the lock screen"
        case (false, true): return "On the desktop"
        case (false, false): return "Chosen, desktop playback is off"
        }
    }
}

private struct Thumbnail: View {
    let url: URL
    let version: Int

    var body: some View {
        if let image = NSImage(contentsOf: url) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
        } else {
            Rectangle()
                .fill(.quaternary)
                .overlay {
                    Image(systemName: "film")
                        .font(.title)
                        .foregroundStyle(.tertiary)
                }
        }
    }
}

// MARK: - Empty state and banner

private struct EmptyLibraryView: View {
    let isDropTargeted: Bool
    let choose: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "film.stack")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.secondary)
            Text("Drop videos here")
                .font(.title2.weight(.semibold))
            Text("Each video plays on your desktop right away. Ether Wallpapers also converts it for the lock screen, which takes a few minutes for a 4K video.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 380)
            Button("Choose Videos…", action: choose)
                .controlSize(.large)
                .padding(.top, 4)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.35),
                              style: StrokeStyle(lineWidth: isDropTargeted ? 3 : 1.5, dash: [7, 6]))
                .padding(20)
        }
    }
}

private struct BannerView: View {
    @Environment(AppModel.self) private var model
    let banner: Banner

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: banner.kind == .error ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .foregroundStyle(banner.kind == .error ? Color.orange : Color.accentColor)
            Text(banner.text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if banner.action == .openWallpaperSettings {
                Button("Open Wallpaper Settings") { AerialStore.openWallpaperSettings() }
                    .controlSize(.small)
            }
            Button {
                model.banner = nil
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help("Dismiss")
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}
