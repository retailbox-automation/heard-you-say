// swift-tools-version:6.0
import PackageDescription

// Firebase AI Logic glue for Heard You Say. Pinned to Firebase Apple SDK 12.19.3: it is the last line with
// `HybridModel` (on-device Apple Foundation Models first, Gemini in the cloud second) for iOS 26, and the
// demo iPhone runs iOS 26.6.2. SDK 13.x removed HybridModel in favour of Apple's LanguageModelSession with
// GeminiLanguageModel, which needs iOS 27 (see NIGHT-RESUME.md).
let package = Package(
    name: "HYSFirebase",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: [.library(name: "HYSFirebase", targets: ["HYSFirebase"])],
    dependencies: [
        .package(url: "https://github.com/firebase/firebase-ios-sdk", exact: "12.19.3"),
        .package(path: "../HeardYouSayCore"),
    ],
    targets: [
        .target(name: "HYSFirebase", dependencies: [
            .product(name: "FirebaseAILogic", package: "firebase-ios-sdk"),
            .product(name: "FirebaseAppCheck", package: "firebase-ios-sdk"),
            .product(name: "FirebaseAuth", package: "firebase-ios-sdk"),
            .product(name: "FirebaseRemoteConfig", package: "firebase-ios-sdk"),
            .product(name: "HYSCore", package: "HeardYouSayCore"),
            .product(name: "HYSTools", package: "HeardYouSayCore"),
        ]),
        .executableTarget(name: "hys-smoke", dependencies: ["HYSFirebase"]),
        .testTarget(name: "HYSFirebaseTests", dependencies: ["HYSFirebase"]),
    ]
)
