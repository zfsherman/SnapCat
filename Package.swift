// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SnapCat",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "SnapCatCore",
            targets: ["SnapCatCore"]
        ),
        .executable(
            name: "SnapCatApp",
            targets: ["SnapCatApp"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.11.2")
    ],
    targets: [
        .target(
            name: "SnapCatCore",
            path: "Sources/SnapCatCore",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("Carbon"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreImage"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("AppKit")
            ]
        ),
        .executableTarget(
            name: "SnapCatApp",
            dependencies: [
                "SnapCatCore",
                .product(name: "Sparkle", package: "Sparkle")
            ],
            path: "Sources/SnapCatApp",
            resources: [
                .copy("Resources/BrandIcon.png")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "SnapCatCoreTests",
            dependencies: ["SnapCatCore", "SnapCatApp"],
            path: "Tests/SnapCatCoreTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
