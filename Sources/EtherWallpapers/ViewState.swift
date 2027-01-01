import SwiftUI

/// SwiftUI's `State` property wrapper. Since the macOS 27 SDK, writing `@State` picks a macro
/// whose plugin only ships with Xcode; the alias keeps the app building with just the
/// Command Line Tools.
typealias ViewState = SwiftUI.State
