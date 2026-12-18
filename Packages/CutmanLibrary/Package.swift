// swift-tools-version:6.0
// The photo library (PhotoKit): which videos to send (ARCHITETTURA § 5.3, § 8).
import PackageDescription

let package = Package(
    name: "CutmanLibrary",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "CutmanLibrary", targets: ["CutmanLibrary"])
    ],
    targets: [
        .target(name: "CutmanLibrary"),
        .testTarget(name: "CutmanLibraryTests", dependencies: ["CutmanLibrary"]),
    ]
)
