import CoreVideo
import Foundation
import Metal

/// Cuts a part out of the camera's frames before they are encoded: a copy made
/// by the GPU, bit by bit. Neither the colours nor their tags change, so a Log
/// stays a Log; and the camera has its buffer back at once.
///
/// Not `AVVideoScalingModeKey`, which would also convert what it scales, nor
/// the clean aperture, which only asks the player to hide the rest.
/// One queue owns it.
final class FrameCropper {
    private let queue: MTLCommandQueue
    private let textures: FrameTextures
    /// The Standard and the original have two formats, in the same take.
    private var pools: [OSType: FramePool] = [:]

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw LUTRendererError.noMetal
        }
        self.queue = queue
        textures = try FrameTextures(device: device)
    }

    func cut(_ part: FrameCrop, of source: CVPixelBuffer) throws -> CVPixelBuffer {
        let format = CVPixelBufferGetPixelFormatType(source)
        guard CVPixelBufferGetPlaneCount(source) == 2 else { throw LUTRendererError.unsupportedPixelFormat(format) }
        guard part.x + part.width <= CVPixelBufferGetWidth(source), part.height <= CVPixelBufferGetHeight(source) else {
            throw LUTRendererError.failed("crop")
        }
        let output = try pools[format, default: FramePool()].buffer(
            like: source, width: part.width, height: part.height, format: format)
        guard let commands = queue.makeCommandBuffer(), let encoder = commands.makeBlitCommandEncoder() else {
            throw LUTRendererError.failed("command buffer")
        }
        var planes: [CVMetalTexture] = []
        do {
            for plane in 0...1 {
                let from = try textures.texture(source, plane: plane, writable: false)
                let to = try textures.texture(output, plane: plane, writable: true)
                planes += [from, to]
                guard let from = CVMetalTextureGetTexture(from), let to = CVMetalTextureGetTexture(to) else {
                    throw LUTRendererError.failed("plane \(plane)")
                }
                encoder.copy(
                    from: from, sourceSlice: 0, sourceLevel: 0,
                    // The second plane is half as wide: a pair for two pixels.
                    sourceOrigin: MTLOrigin(x: part.x / (plane + 1), y: 0, z: 0),
                    sourceSize: MTLSize(width: to.width, height: to.height, depth: 1),
                    to: to, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
            }
        } catch {
            // Metal closes the app for an encoder left open.
            encoder.endEncoding()
            throw error
        }
        encoder.endEncoding()
        commands.commit()
        // The texture wrappers must live until the GPU is done.
        withExtendedLifetime(planes) { commands.waitUntilCompleted() }
        if let error = commands.error { throw LUTRendererError.failed(error.localizedDescription) }
        return output
    }
}
