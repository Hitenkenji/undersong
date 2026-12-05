// swift-tools-version:6.0
import PackageDescription

// Platform-neutral logic shared by the iPhone app, its widgets and the Safari
// extension. Nothing in here imports UIKit, AVFoundation or StoreKit, so the
// whole package builds and tests on Linux CI as well as on a Mac.
let package = Package(
    name: "UndersongCore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "UndersongCore", targets: ["UndersongCore"]),
    ],
    targets: [
        .target(name: "UndersongCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "UndersongCoreTests", dependencies: ["UndersongCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
