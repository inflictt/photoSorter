// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PhotoSorter",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "PhotoSorter", targets: ["PhotoSorter"])
    ],
    targets: [
        .executableTarget(
            name: "PhotoSorter",
            path: "Sources/PhotoSorter",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ImageIO"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("Vision")
            ]
        ),
        .testTarget(
            name: "PhotoSorterTests",
            dependencies: ["PhotoSorter"],
            path: "Tests/PhotoSorterTests",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
