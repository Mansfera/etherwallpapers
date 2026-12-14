// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EtherWallpapers",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "EtherWallpapers", targets: ["EtherWallpapers"]),
        .executable(name: "aerial-encode", targets: ["aerial-encode"]),
    ],
    targets: [
        .target(name: "AerialKit"),
        .executableTarget(name: "EtherWallpapers", dependencies: ["AerialKit"]),
        .executableTarget(name: "aerial-encode", dependencies: ["AerialKit"]),
    ],
    swiftLanguageModes: [.v5]
)
