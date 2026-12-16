// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AutoMac",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "AutoMacCore",
            targets: ["AutoMacCore"]
        ),
        .executable(
            name: "AutoMac",
            targets: ["AutoMac"]
        )
    ],
    targets: [
        .target(
            name: "AutoMacCore",
            path: "Sources/AutoMacCore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Security"),
                .linkedFramework("Speech"),
                .linkedFramework("Vision")
            ]
        ),
        .executableTarget(
            name: "AutoMac",
            dependencies: ["AutoMacCore"],
            path: "Sources/AutoMac"
        ),
        .testTarget(
            name: "AutoMacTests",
            dependencies: ["AutoMacCore"],
            path: "Tests/AutoMacTests"
        )
    ]
)
