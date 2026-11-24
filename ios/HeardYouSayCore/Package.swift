// swift-tools-version:6.0
import PackageDescription

// Heard You Say core without screens: estimate model, spoken-number normalizer, plausibility checks,
// sums in cents (HYSCore) and the on-device Foundation Models tools add_line_item / tick_checklist /
// flag_unclear (HYSTools). Firebase AI Logic glue lives in ../HYSFirebase so this package builds and
// tests without the Firebase SDK.
let package = Package(
    name: "HeardYouSayCore",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: [
        .library(name: "HYSCore", targets: ["HYSCore"]),
        .library(name: "HYSTools", targets: ["HYSTools"]),
    ],
    targets: [
        .target(name: "HYSCore"),
        .target(name: "HYSTools", dependencies: ["HYSCore"]),
        .testTarget(name: "HYSCoreTests", dependencies: ["HYSCore"]),
        .testTarget(name: "HYSToolsTests", dependencies: ["HYSTools", "HYSCore"]),
    ]
)
