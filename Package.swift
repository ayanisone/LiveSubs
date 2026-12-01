// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LiveSubs",
    platforms: [.macOS(.v14)],
    targets: [
        // Objective-C: Core Audio process tap on the system output (or one chosen device).
        .target(
            name: "TapCapture",
            path: "Sources/TapCapture",
            publicHeadersPath: "include",
            cSettings: [.unsafeFlags(["-fobjc-arc"])],
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("Foundation"),
            ]
        ),
        // Swift: menu bar app, STT engines, translation, captions overlay.
        .executableTarget(
            name: "LiveSubs",
            dependencies: ["TapCapture"],
            path: "Sources/LiveSubs",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Carbon"),
                .linkedFramework("SwiftUI"),
            ]
        ),
    ]
)
