// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "hys-bridge",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(name: "hys-bridge", swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
