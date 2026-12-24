import CoreGraphics
import CoreVideo
import Foundation

/// The picture of a moment, small and upright, without any LUT: from it the
/// strip draws one thumbnail per LUT. It holds no buffer of the camera.
public struct SmallFrame: Sendable, Equatable {
    public static let longSide = 192

    public let width: Int
    public let height: Int
    /// R, G, B in 0...1, by rows from the top.
    let pixels: [SIMD3<Float>]

    /// Reads a few points of a camera frame: quick enough for the frames'
    /// queue. `nil` for a format that is not the camera's.
    /// - Parameter rotation: clockwise degrees that show the frame upright.
    public init?(_ frame: CVPixelBuffer, rotation: Int, longSide: Int = SmallFrame.longSide) {
        guard CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess
        else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let lumaBase = CVPixelBufferGetBaseAddressOfPlane(frame, 0),
            let chromaBase = CVPixelBufferGetBaseAddressOfPlane(frame, 1)
        else { return nil }
        let size = CGSize(width: CVPixelBufferGetWidth(frame), height: CVPixelBufferGetHeight(frame))
        let long = max(size.width, size.height)
        guard long > 0, min(size.width, size.height) >= 8 else { return nil }
        let turned = ((rotation % 180) + 180) % 180 == 90
        let shown = turned ? CGSize(width: size.height, height: size.width) : size
        let width = max(1, Int((shown.width * CGFloat(longSide) / long).rounded()))
        let height = max(1, Int((shown.height * CGFloat(longSide) / long).rounded()))
        let geometry = PreviewGeometry(
            frame: size, view: CGSize(width: width, height: height), rotation: rotation)
        let luma = lumaBase.assumingMemoryBound(to: UInt8.self)
        let chroma = chromaBase.assumingMemoryBound(to: UInt8.self)
        let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(frame, 0)
        let chromaRow = CVPixelBufferGetBytesPerRowOfPlane(frame, 1)
        var pixels: [SIMD3<Float>] = []
        pixels.reserveCapacity(width * height)
        for row in 0..<height {
            for column in 0..<width {
                let place = CGPoint(x: CGFloat(column) + 0.5, y: CGFloat(row) + 0.5)
                guard let point = geometry.sensorPoint(at: place) else {
                    pixels.append(.zero)
                    continue
                }
                let x = min(Int(point.x * size.width), Int(size.width) - 4) & ~1
                let y = min(Int(point.y * size.height), Int(size.height) - 4) & ~1
                // 4x4 of light: less noise than one point.
                var sum = 0
                for dy in 0..<4 {
                    let line = luma + (y + dy) * lumaRow + x
                    sum += Int(line[0]) + Int(line[1]) + Int(line[2]) + Int(line[3])
                }
                let light = (Float(sum) / 16 - 16) / 219
                let colour = chroma + y / 2 * chromaRow + x
                let cb = (Float(colour[0]) - 128) / 224
                let cr = (Float(colour[1]) - 128) / 224
                pixels.append(
                    SIMD3(light + 1.5748 * cr, light - 0.187324 * cb - 0.468124 * cr, light + 1.8556 * cb)
                        .clamped(lowerBound: .zero, upperBound: .one))
            }
        }
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    /// The thumbnail of a LUT; `nil` = of «Nessuno».
    func image(with table: CubeLUT?) -> CGImage? {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(pixels.count * 4)
        for pixel in pixels {
            let color = ((table?.color(for: pixel) ?? pixel) * 255).rounded(.toNearestOrAwayFromZero)
            bytes.append(UInt8(color.x))
            bytes.append(UInt8(color.y))
            bytes.append(UInt8(color.z))
            bytes.append(255)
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

/// One answer, whoever comes first.
final class Reply<Value: Sendable>: @unchecked Sendable {
    // @unchecked: `continuation` is touched only under `lock`.
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?

    init(_ continuation: CheckedContinuation<Value, Never>) {
        self.continuation = continuation
    }

    func send(_ value: Value) {
        let waiting = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(returning: value)
    }
}
