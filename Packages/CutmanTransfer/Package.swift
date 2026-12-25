// swift-tools-version:6.0
// Saved queue (SwiftData), file parts, uploads to the regia (ARCHITETTURA § 5).
import PackageDescription

let package = Package(
    name: "CutmanTransfer",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "CutmanTransfer", targets: ["CutmanTransfer"])
    ],
    dependencies: [
        .package(path: "../CutmanProtocol")
    ],
    targets: [
        .target(name: "CutmanTransfer", dependencies: ["CutmanProtocol"]),
        .testTarget(
            name: "CutmanTransferTests",
            dependencies: [
                "CutmanTransfer",
                .product(name: "CutmanInteropSupport", package: "CutmanProtocol"),
            ],
            // Read from their place in the checkout, like the contract's.
            exclude: ["Fixtures"]),
    ]
)
