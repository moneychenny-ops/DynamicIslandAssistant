// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "DynamicIslandAssistant",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(
            name: "DynamicIslandAssistant",
            targets: ["DynamicIslandAssistant"]
        )
    ],
    targets: [
        .executableTarget(
            name: "DynamicIslandAssistant",
            path: "Sources/DynamicIslandAssistant",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("Carbon"),
                .linkedFramework("Vision"),
                .linkedFramework("ScreenCaptureKit")
            ]
        )
    ]
)
