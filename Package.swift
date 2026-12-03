// swift-tools-version: 5.9

import PackageDescription

let version = "1.4.2"
let baseURL = "https://github.com/TimOliver/libavif-cocoa/releases/download/\(version)"

let package = Package(
    name: "libavif-cocoa",
    platforms: [
        .iOS(.v16),
        .macOS(.v13)
    ],
    products: [
        .library(name: "avif", targets: ["avif"]),
    ],
    targets: [
        .binaryTarget(
            name: "avif",
            url: "\(baseURL)/libavif-v\(version)-xcframework-avif-static.zip",
            checksum: "9a6f5c0ef84b4ad49fe14e5df2e025713133ad2e3da7b02a828f6cf26bc00889"
        ),
    ]
)
