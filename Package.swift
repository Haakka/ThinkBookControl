// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ThinkBookControl",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "ThinkBookShared", targets: ["ThinkBookShared"]),
        .library(name: "ThinkBookAppCore", targets: ["ThinkBookAppCore"]),
        .executable(name: "thinkbook-controld", targets: ["thinkbook-controld"]),
        .executable(name: "thinkbook-cli", targets: ["thinkbook-cli"]),
        .executable(name: "ThinkBookControlApp", targets: ["ThinkBookControlApp"]),
    ],
    targets: [
        .target(name: "CThinkBookABI", path: "Sources/CThinkBookABI", publicHeadersPath: "include"),
        .target(
            name: "CNvrmTelemetry",
            path: "Sources/CNvrmTelemetry",
            publicHeadersPath: "include",
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]
        ),
        .target(name: "ThinkBookShared", dependencies: ["CThinkBookABI"]),
        .target(
            name: "ThinkBookAppCore",
            dependencies: ["ThinkBookShared"],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("IOKit"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("Foundation"),
            ]
        ),
        .executableTarget(
            name: "thinkbook-controld",
            dependencies: ["ThinkBookShared", "CThinkBookABI", "CNvrmTelemetry"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("Foundation")]
        ),
        .executableTarget(name: "thinkbook-cli", dependencies: ["ThinkBookShared"]),
        .executableTarget(
            name: "ThinkBookControlApp",
            dependencies: ["ThinkBookShared", "ThinkBookAppCore"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("IOKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        .testTarget(name: "ThinkBookSharedTests", dependencies: ["ThinkBookShared", "CNvrmTelemetry"]),
        .testTarget(name: "ThinkBookControlAppTests", dependencies: ["ThinkBookControlApp"],
                    swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "ThinkBookAppCoreTests", dependencies: ["ThinkBookAppCore", "ThinkBookShared"]),
        .testTarget(name: "ThinkBookDaemonTests", dependencies: ["thinkbook-controld", "ThinkBookShared"],
                    swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
