// swift-tools-version:6.0
// Requests, errors, session signature and server key pinning (ARCHITETTURA § 4, § 7).
import PackageDescription

let package = Package(
    name: "CutmanProtocol",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "CutmanProtocol", targets: ["CutmanProtocol"]),
        // TESTS ONLY: the real regia of the interop tests (cutman-ai's
        // scripts/mobile_dev_server.py). Only test targets depend on it,
        // never the app.
        .library(name: "CutmanInteropSupport", targets: ["CutmanInteropSupport"]),
    ],
    targets: [
        .target(name: "CutmanProtocol"),
        .target(name: "CutmanInteropSupport", dependencies: ["CutmanProtocol"]),
        .testTarget(
            name: "CutmanProtocolTests",
            dependencies: ["CutmanProtocol", "CutmanInteropSupport"],
            // Resources/Contract = copy of the server's contract
            // (scripts/sync-contract.sh); Resources/Pinning = self-signed test
            // certificates and their expected pins.
            resources: [.copy("Resources")]
        ),
    ]
)
