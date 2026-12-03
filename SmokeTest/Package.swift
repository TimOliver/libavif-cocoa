// swift-tools-version: 5.9

import PackageDescription

// Consumes the locally built XCFramework the way an app would. `sh build.sh test`
// copies build-combined/avif-static.xcframework next to this file first, because
// SwiftPM only accepts a binary target that lives inside the package.
let package = Package(
    name: "SmokeTest",
    platforms: [
        .iOS(.v16),
        .macOS(.v13)
    ],
    targets: [
        .binaryTarget(name: "avif", path: "avif-static.xcframework"),
        .target(name: "CSmoke", dependencies: ["avif"]),
        .testTarget(
            name: "SmokeTests",
            dependencies: ["CSmoke", "avif"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
