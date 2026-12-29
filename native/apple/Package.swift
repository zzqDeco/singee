// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "SingeeApple",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v27),
        .iOS(.v27),
    ],
    products: [
        .library(
            name: "SingeeApple",
            targets: ["SingeeApple"]
        ),
    ],
    targets: [
        .target(
            name: "SingeeRT",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("AudioToolbox", .when(platforms: [.macOS, .iOS])),
                .linkedFramework("CoreAudio", .when(platforms: [.macOS])),
            ]
        ),
        .target(
            name: "SingeeAudioShared",
            linkerSettings: [
                .linkedFramework("AudioToolbox", .when(platforms: [.macOS, .iOS])),
                .linkedFramework("AVFAudio", .when(platforms: [.macOS, .iOS])),
                .linkedFramework("AVFoundation", .when(platforms: [.macOS, .iOS])),
                .linkedFramework("CoreGraphics", .when(platforms: [.macOS, .iOS])),
                .linkedFramework("CoreImage", .when(platforms: [.macOS, .iOS])),
                .linkedFramework("CoreMedia", .when(platforms: [.macOS, .iOS])),
                .linkedFramework("CoreText", .when(platforms: [.macOS, .iOS])),
                .linkedFramework("CoreVideo", .when(platforms: [.macOS, .iOS])),
                .linkedFramework("ImageIO", .when(platforms: [.macOS, .iOS])),
            ]
        ),
        .target(
            name: "SingeeAudioMac",
            dependencies: ["SingeeRT", "SingeeAssets", "SingeeAudioShared"],
            linkerSettings: [
                .linkedFramework("AppKit", .when(platforms: [.macOS])),
                .linkedFramework("AudioToolbox", .when(platforms: [.macOS])),
                .linkedFramework("AVFAudio", .when(platforms: [.macOS])),
                .linkedFramework("AVFoundation", .when(platforms: [.macOS])),
                .linkedFramework("CoreAudio", .when(platforms: [.macOS])),
            ]
        ),
        .target(
            name: "SingeeAudioIOS",
            dependencies: ["SingeeRT", "SingeeAssets", "SingeeAudioShared"],
            linkerSettings: [
                .linkedFramework("AudioToolbox", .when(platforms: [.iOS])),
                .linkedFramework("AVFAudio", .when(platforms: [.iOS])),
                .linkedFramework("AVFoundation", .when(platforms: [.iOS])),
                .linkedFramework("CoreMedia", .when(platforms: [.iOS])),
            ]
        ),
        .target(
            name: "SingeeAppleML"
        ),
        .target(
            name: "SingeeAssets",
            resources: [
                .process("Resources"),
            ]
        ),
        .target(
            name: "SingeeApple",
            dependencies: [
                "SingeeAudioShared",
                "SingeeAudioMac",
                "SingeeAudioIOS",
                "SingeeAppleML",
                "SingeeAssets",
            ]
        ),
        .testTarget(
            name: "SingeeAppleTests",
            dependencies: [
                "SingeeApple",
                "SingeeAppleML",
                "SingeeAssets",
                "SingeeAudioShared",
                "SingeeAudioMac",
                "SingeeRT",
            ]
        ),
    ],
    cLanguageStandard: .c11
)
