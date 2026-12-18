// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "SingeeApple",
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
            publicHeadersPath: "include"
        ),
        .target(
            name: "SingeeAudioMac",
            dependencies: ["SingeeRT"]
        ),
        .target(
            name: "SingeeAudioIOS",
            dependencies: ["SingeeRT"]
        ),
        .target(
            name: "SingeeAppleML"
        ),
        .target(
            name: "SingeeAssets"
        ),
        .target(
            name: "SingeeApple",
            dependencies: [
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
                "SingeeRT",
            ]
        ),
    ],
    cLanguageStandard: .c99
)
