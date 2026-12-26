import CoreVideo
import Foundation
import Testing

@testable import CutmanCamera

/// A frame of one colour, as the camera delivers it.
func frame(_ rgb: SIMD3<Float>, width: Int = 640, height: Int = 360) throws -> CVPixelBuffer {
    var made: CVPixelBuffer?
    let attributes: [CFString: Any] = [
        kCVPixelBufferIOSurfacePropertiesKey: [String: Any](), kCVPixelBufferMetalCompatibilityKey: true,
    ]
    CVPixelBufferCreate(
        nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attributes as CFDictionary, &made)
    let buffer = try #require(made)
    let y = rgb.x * 0.2126 + rgb.y * 0.7152 + rgb.z * 0.0722
    let bytes = [
        UInt8((y * 219 + 16).rounded()), UInt8(((rgb.z - y) / 1.8556 * 224 + 128).rounded()),
        UInt8(((rgb.x - y) / 1.5748 * 224 + 128).rounded()),
    ]
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    memset(
        CVPixelBufferGetBaseAddressOfPlane(buffer, 0), Int32(bytes[0]),
        CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) * height)
    let chroma = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 1)).assumingMemoryBound(to: UInt8.self)
    let count = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * height / 2
    for i in stride(from: 0, to: count - 1, by: 2) {
        chroma[i] = bytes[1]
        chroma[i + 1] = bytes[2]
    }
    return buffer
}

/// What a test wanted to read is not there.
private struct NoPlane: Error, CustomStringConvertible {
    let description: String
}

/// Not `#require`: in an optimized build it crashes when it fails here, and
/// says nothing.
private func plane(_ index: Int, of buffer: CVPixelBuffer) throws -> UnsafeMutablePointer<UInt8> {
    if let base = CVPixelBufferGetBaseAddressOfPlane(buffer, index) { return base.assumingMemoryBound(to: UInt8.self) }
    throw NoPlane(
        description: "no plane \(index) of \(CVPixelBufferGetPlaneCount(buffer)): format "
            + "\(CVPixelBufferGetPixelFormatType(buffer)), \(CVPixelBufferGetWidth(buffer))x\(CVPixelBufferGetHeight(buffer))")
}

func color(of buffer: CVPixelBuffer, x: Int, y: Int) throws -> SIMD3<Float> {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let (luma, chroma) = (try plane(0, of: buffer), try plane(1, of: buffer))
    let l = (Float(luma[y * CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) + x]) - 16) / 219
    let at = (y / 2) * CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) + (x / 2) * 2
    let cb = (Float(chroma[at]) - 128) / 224
    let cr = (Float(chroma[at + 1]) - 128) / 224
    return SIMD3(l + 1.5748 * cr, l - 0.187324 * cb - 0.468124 * cr, l + 1.8556 * cb)
}

/// A chart: `colours` in cells, row by row.
func fill(_ buffer: CVPixelBuffer, columns: Int, colours: [SIMD3<Float>]) throws {
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let luma = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 0)).assumingMemoryBound(to: UInt8.self)
    let chroma = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 1)).assumingMemoryBound(to: UInt8.self)
    let (width, height) = (CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer))
    let (lumaRow, chromaRow) = (
        CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
    )
    let rows = colours.count / columns
    for y in 0..<height {
        for x in 0..<width {
            let rgb = colours[min(y * rows / height, rows - 1) * columns + x * columns / width]
            let l = rgb.x * 0.2126 + rgb.y * 0.7152 + rgb.z * 0.0722
            luma[y * lumaRow + x] = UInt8((l * 219 + 16).rounded())
            guard x % 2 == 0, y % 2 == 0 else { continue }
            chroma[y / 2 * chromaRow + x] = UInt8(((rgb.z - l) / 1.8556 * 224 + 128).rounded())
            chroma[y / 2 * chromaRow + x + 1] = UInt8(((rgb.x - l) / 1.5748 * 224 + 128).rounded())
        }
    }
}

/// The pixels of a frame, without the padding of the rows.
func bytes(of buffer: CVPixelBuffer) throws -> [Data] {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    return try (0...1).map { plane in
        let base = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, plane))
        let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
        let width = CVPixelBufferGetWidthOfPlane(buffer, plane) * (plane + 1)
        return (0..<CVPixelBufferGetHeightOfPlane(buffer, plane)).reduce(into: Data()) {
            $0.append(Data(bytes: base + $1 * row, count: width))
        }
    }
}

/// Collects what reaches the screen.
final class Screen: @unchecked Sendable {
    // @unchecked: `pictures` is touched only under `lock`.
    private let lock = NSLock()
    private var pictures: [CVPixelBuffer] = []
    var count: Int { lock.withLock { pictures.count } }
    var last: CVPixelBuffer? { lock.withLock { pictures.last } }
    func show(_ picture: CVPixelBuffer) { lock.withLock { pictures.append(picture) } }
}
