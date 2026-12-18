// swift-tools-version:6.0
// Saved queue (SwiftData), file parts, background URLSession (ARCHITETTURA § 5).
import PackageDescription

let package = Package(
    name: "CutmanTransfer",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "CutmanTransfer", targets: ["CutmanTransfer"])
    ],
    targets: [
        .target(name: "CutmanTransfer"),
        .testTarget(name: "CutmanTransferTests", dependencies: ["CutmanTransfer"]),
    ]
)
