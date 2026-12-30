// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OpticalBokehKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "OpticalBokehKit", targets: ["OpticalBokehKit"])],
    targets: [
        .target(name: "OpticalBokehKit", resources: [.process("Shaders/OpticalBokeh.metal")])
    ]
)
