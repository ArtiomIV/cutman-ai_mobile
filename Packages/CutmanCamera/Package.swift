// swift-tools-version:6.0
// The camera (ARCHITETTURA § 8.1). It knows neither the queue, nor the regia,
// nor the photo library: it hands over a finished file.
import PackageDescription

let package = Package(
    name: "CutmanCamera",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "CutmanCamera", targets: ["CutmanCamera"])
    ],
    targets: [
        .target(name: "CutmanCamera"),
        .testTarget(name: "CutmanCameraTests", dependencies: ["CutmanCamera"]),
    ]
)
