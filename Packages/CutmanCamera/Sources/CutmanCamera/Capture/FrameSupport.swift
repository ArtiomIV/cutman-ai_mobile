import CoreVideo
import Foundation
import Metal

/// Hands a reference to the queue that will own it.
struct Unchecked<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// The planes of the camera's frames as Metal textures. One queue owns it.
final class FrameTextures {
    private let cache: CVMetalTextureCache

    init(device: MTLDevice) throws {
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        guard let cache else { throw LUTRendererError.failed("texture cache") }
        self.cache = cache
    }

    /// Lets go of the frames it still remembers; call it when no pass runs.
    func flush() {
        CVMetalTextureCacheFlush(cache, 0)
        flushes += 1
    }
    private(set) var flushes = 0

    /// The result must live until the GPU is done.
    func texture(_ buffer: CVPixelBuffer, plane: Int, writable: Bool) throws -> CVMetalTexture {
        let usage: MTLTextureUsage = writable ? .shaderWrite : .shaderRead
        let attributes = [kCVMetalTextureUsage: usage.rawValue] as CFDictionary
        var texture: CVMetalTexture?
        let format: MTLPixelFormat =
            CameraCurve.isTenBit(buffer)
            ? (plane == 0 ? .r16Unorm : .rg16Unorm) : (plane == 0 ? .r8Unorm : .rg8Unorm)
        let status = CVMetalTextureCacheCreateTextureFromImage(
            nil, cache, buffer, attributes, format,
            CVPixelBufferGetWidthOfPlane(buffer, plane), CVPixelBufferGetHeightOfPlane(buffer, plane), plane, &texture)
        guard status == kCVReturnSuccess, let texture else {
            throw LUTRendererError.failed("plane \(plane): \(status)")
        }
        return texture
    }
}

/// Buffers of our own, never the camera's: it has few, and stops when they are
/// all held. One queue owns it.
struct FramePool {
    private var pool: CVPixelBufferPool?
    private var size = (width: 0, height: 0)

    /// As big as `source`, with its colour tags.
    mutating func buffer(like source: CVPixelBuffer) throws -> CVPixelBuffer {
        try buffer(
            like: source, width: CVPixelBufferGetWidth(source), height: CVPixelBufferGetHeight(source),
            format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
    }

    /// With the colour tags of `source`.
    /// - Parameter format: always the same for one pool.
    mutating func buffer(like source: CVPixelBuffer, width: Int, height: Int, format: OSType) throws -> CVPixelBuffer {
        let wanted = (width: width, height: height)
        if pool == nil || size != wanted {
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: format,
                kCVPixelBufferWidthKey: wanted.width, kCVPixelBufferHeightKey: wanted.height,
                kCVPixelBufferIOSurfacePropertiesKey: [String: Any](),
                kCVPixelBufferMetalCompatibilityKey: true,
            ]
            var created: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &created)
            pool = created
            size = wanted
        }
        var buffer: CVPixelBuffer?
        if let pool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) }
        guard let buffer else { throw LUTRendererError.failed("pixel buffer") }
        CVBufferPropagateAttachments(source, buffer)
        return buffer
    }

    /// Gives the memory back.
    mutating func empty() { pool = nil }
}

extension MTLComputeCommandEncoder {
    /// One thread per chroma sample: a 2x2 block of pixels.
    func dispatch(_ pipeline: MTLComputePipelineState, over frame: CVPixelBuffer) {
        let width = pipeline.threadExecutionWidth
        let group = MTLSize(width: width, height: pipeline.maxTotalThreadsPerThreadgroup / width, depth: 1)
        dispatchThreadgroups(
            MTLSize(
                width: (CVPixelBufferGetWidthOfPlane(frame, 1) + group.width - 1) / group.width,
                height: (CVPixelBufferGetHeightOfPlane(frame, 1) + group.height - 1) / group.height, depth: 1),
            threadsPerThreadgroup: group)
    }
}
