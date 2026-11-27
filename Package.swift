// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StreamSub",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "StreamSub", targets: ["StreamSub"])
    ],
    targets: [
        .executableTarget(
            name: "StreamSub",
            path: "Sources/StreamSub",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("Speech"),
                .linkedFramework("Translation")
            ]
        )
    ]
)
