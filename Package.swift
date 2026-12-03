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
            checksum: "0000000000000000000000000000000000000000000000000000000000000000"
        ),
    ]
)
