import CoreGraphics
import CutmanCamera
import Foundation
import Observation

/// What a LUT does to a few colours of a ring (skin, red, blue, the lights),
/// where there is no live picture: the settings with the camera closed, and
/// the first second of the strip.
@MainActor
@Observable
final class LUTSamples {
    private var images: [String: CGImage] = [:]

    func image(for id: String?) -> CGImage? { images[id ?? ""] }

    /// - Parameter table: reads the colours; `nil` = as they are.
    func make(_ id: String?, table: @escaping @Sendable () -> CubeLUT?) async {
        guard images[id ?? ""] == nil else { return }
        images[id ?? ""] = await Task.detached(priority: .utility) { Self.draw(table()) }.value
    }

    nonisolated static let width = 96
    nonisolated static let height = 54

    private nonisolated static let colors: [SIMD3<Float>] = [
        SIMD3(0.76, 0.50, 0.36), SIMD3(0.45, 0.27, 0.18), SIMD3(0.80, 0.12, 0.12), SIMD3(0.12, 0.25, 0.75),
        SIMD3(0.79, 0.75, 0.66),
    ]

    /// Five colours from shadow to light, over a ramp of greys.
    nonisolated static func draw(_ table: CubeLUT?) -> CGImage? {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let along = Float(x) / Float(width - 1)
                let down = Float(y) / Float(height - 1)
                let color =
                    down > 0.72
                    ? SIMD3(repeating: along)
                    : colors[min(x * colors.count / width, colors.count - 1)] * (1.25 - down)
                let input = color.clamped(lowerBound: .zero, upperBound: .one)
                let shown = (table?.color(for: input) ?? input).clamped(lowerBound: .zero, upperBound: .one) * 255
                bytes.append(contentsOf: [UInt8(shown.x), UInt8(shown.y), UInt8(shown.z), 255])
            }
        }
        guard let space = CGColorSpace(name: CGColorSpace.itur_709),
            let provider = CGDataProvider(data: Data(bytes) as CFData)
        else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil,
            shouldInterpolate: true, intent: .defaultIntent)
    }
}
