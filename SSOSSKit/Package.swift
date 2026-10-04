// swift-tools-version:6.0
//
//  Package.swift
//  SSOSSKit
//

import PackageDescription

let package = Package(
    name: "SSOSSKit",
    // macOS is here so the whole analysis can be unit-tested on a Mac without a
    // simulator. Nothing in the package touches UIKit or AVFoundation.
    platforms: [
        .iOS(.v16),
        .macOS(.v14),
    ],
    products: [
        .library(name: "SSOSSKit", targets: ["SSOSSKit"]),
    ],
    dependencies: [],
    targets: [
        .target(name: "SSOSSKit", dependencies: []),
        .testTarget(
            name: "SSOSSKitTests",
            dependencies: ["SSOSSKit"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
