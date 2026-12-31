// swift-tools-version: 5.9

import PackageDescription

/// Photo list, edit history, shortcuts and canvas math of the Mac app. Foundation only.
let package = Package(
    name: "SOLBELibrary",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "SOLBELibrary", targets: ["SOLBELibrary"])],
    targets: [
        .target(name: "SOLBELibrary"),
        .testTarget(name: "SOLBELibraryTests", dependencies: ["SOLBELibrary"]),
    ]
)
