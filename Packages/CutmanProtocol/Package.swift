// swift-tools-version:6.0
// Requests, errors, session signature and server key pinning (ARCHITETTURA § 4, § 7).
import PackageDescription

let package = Package(
    name: "CutmanProtocol",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "CutmanProtocol", targets: ["CutmanProtocol"])
    ],
    targets: [
        .target(name: "CutmanProtocol"),
        .testTarget(
            name: "CutmanProtocolTests",
            dependencies: ["CutmanProtocol"],
            // Resources/Contract = copy of the server's contract
            // (scripts/sync-contract.sh); Resources/Pinning = self-signed test
            // certificates and their expected pins.
            resources: [.copy("Resources")]
        ),
    ]
)
