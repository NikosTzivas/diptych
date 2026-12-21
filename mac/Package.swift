// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Diptych",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "CVirtualDisplay",
            linkerSettings: [.linkedFramework("CoreGraphics"), .linkedFramework("AppKit")]
        ),
        .executableTarget(name: "Diptych", dependencies: ["CVirtualDisplay"]),
    ]
)
