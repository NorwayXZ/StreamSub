// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "StreamSub",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "StreamSub", targets: ["StreamSub"])
    ],
    targets: [
        .executableTarget(
            name: "StreamSub",
            path: "Sources/StreamSub",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("Speech")
            ]
        )
    ]
)
