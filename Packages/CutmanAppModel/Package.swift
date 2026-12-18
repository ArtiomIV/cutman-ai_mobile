// swift-tools-version:6.0
// What the screens show and do (T16.15): view-models, Italian texts, colour
// roles, the pairing flow, the queue driver. No UIKit, no PhotoKit, no
// AVFoundation here (the app glues those in), so `swift test` runs on macOS.
import PackageDescription

let package = Package(
    name: "CutmanAppModel",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "CutmanAppModel", targets: ["CutmanAppModel"])
    ],
    dependencies: [
        .package(path: "../CutmanProtocol"),
        .package(path: "../CutmanTransfer"),
    ],
    targets: [
        .target(
            name: "CutmanAppModel",
            dependencies: [
                .product(name: "CutmanProtocol", package: "CutmanProtocol"),
                .product(name: "CutmanTransfer", package: "CutmanTransfer"),
            ]),
        .testTarget(
            name: "CutmanAppModelTests",
            dependencies: [
                "CutmanAppModel",
                .product(name: "CutmanInteropSupport", package: "CutmanProtocol"),
            ]),
    ]
)
