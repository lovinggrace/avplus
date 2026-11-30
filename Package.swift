// swift-tools-version:6.2

import PackageDescription

let package = Package(
    name: "AVPlus",
    // iOS 26 is required for on-device subtitle generation (SpeechAnalyzer / SpeechTranscriber).
    platforms: [.iOS(.v26), .macOS(.v26), .tvOS(.v26), .visionOS(.v26)],
    products: [
        .library(name: "AVPlus", targets: ["AVPlus"]),
    ],
    targets: [
        .target(
            name: "AVPlus",
            dependencies: ["MPVCore"]
        ),
        // MPVKit's LGPL build of mpv and FFmpeg as one dynamic framework, so an app can meet the LGPL
        // (the libraries must be replaceable). Built by Scripts/build-mpvcore.sh and published as a
        // release of this repository; a new build needs a new release and checksum here.
        .binaryTarget(
            name: "MPVCore",
            url: "https://github.com/lovinggrace/avplus/releases/download/mpvcore-1.0.0/MPVCore.xcframework.zip",
            checksum: "5c82efe2f7139b7daa2dd7cd23a8263386b2f73c4f0df2c9946fad40e6fa06bb"
        ),
        .testTarget(
            name: "AVPlusTests",
            dependencies: ["AVPlus"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
