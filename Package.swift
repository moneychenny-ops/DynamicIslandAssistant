// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "DynamicIslandAssistant",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(
            name: "DynamicIslandAssistant",
            targets: ["DynamicIslandAssistant"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/lihaoyun6/AECAudioStream.git", branch: "main"),
        .package(path: "Vendor/KeyboardShortcuts"),
        .package(url: "https://github.com/hidden-spectrum/SwiftLAME.git", revision: "e8256a8151594f47f103c742f684253c6c44871d")
    ],
    targets: [
        .executableTarget(
            name: "DynamicIslandAssistant",
            dependencies: [
                .product(name: "AECAudioStream", package: "AECAudioStream"),
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts"),
                .product(name: "SwiftLAME", package: "SwiftLAME")
            ],
            path: "Sources/DynamicIslandAssistant",
            resources: [
                .process("QuickRecorder/Resources")
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AVKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("CoreMediaIO"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("Carbon"),
                .linkedFramework("Vision"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("IOKit"),
                .linkedFramework("Quartz"),
                .linkedFramework("UserNotifications")
            ]
        )
    ]
)
