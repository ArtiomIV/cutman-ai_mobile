import CoreVideo
import Foundation
import Metal

public enum LUTRendererError: Error, Sendable, Equatable {
    case noMetal
    case unsupportedPixelFormat(OSType)
    case failed(String)
}

/// Applies a LUT to the camera's frames: 8-bit 4:2:0 video range in, the same
/// out, Rec.709. The buffer it returns is what goes both to the screen and to
/// the file.
///
/// `render` is called from one queue (the frames'); `setLUT` from any.
public final class LUTRenderer: @unchecked Sendable {
    // @unchecked: `lut` is touched only under `lock`; `pool`, `poolSize` and
    // the texture cache only inside `render`, on the frames' queue.
    private struct Loaded {
        let texture: MTLTexture
        let parameters: Parameters
    }

    /// Same layout as in the shader.
    private struct Parameters {
        var domainMin: SIMD4<Float>
        var domainScale: SIMD4<Float>
        /// x = intensity, y = (N-1)/N, z = 0.5/N.
        var values: SIMD4<Float>
    }

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
    private let cache: CVMetalTextureCache
    private let lock = NSLock()
    private var lut: Loaded?
    private var pool: CVPixelBufferPool?
    private var poolSize = (width: 0, height: 0)

    public init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw LUTRendererError.noMetal
        }
        let library = try device.makeLibrary(source: Self.shader, options: nil)
        guard let function = library.makeFunction(name: "applyLUT") else {
            throw LUTRendererError.failed("shader")
        }
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        guard let cache else { throw LUTRendererError.failed("texture cache") }
        self.device = device
        self.queue = queue
        self.cache = cache
        pipeline = try device.makeComputePipelineState(function: function)
    }

    /// `nil` = «Nessuno»: the frames pass through untouched.
    public func setLUT(_ table: CubeLUT?, intensity: Float = 1) throws {
        guard let table, intensity > 0 else {
            lock.withLock { lut = nil }
            return
        }
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        // Filterable on every iPhone, unlike 32-bit float; the entries are 0...1.
        descriptor.pixelFormat = .rgba16Unorm
        descriptor.width = table.size
        descriptor.height = table.size
        descriptor.depth = table.size
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw LUTRendererError.failed("LUT texture")
        }
        var texels: [UInt16] = []
        texels.reserveCapacity(table.entries.count * 4)
        for entry in table.entries {
            let scaled = (entry * 65535).rounded(.toNearestOrEven)
            texels += [UInt16(scaled.x), UInt16(scaled.y), UInt16(scaled.z), .max]
        }
        let row = table.size * 8
        texels.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            texture.replace(
                region: MTLRegionMake3D(0, 0, 0, table.size, table.size, table.size), mipmapLevel: 0, slice: 0,
                withBytes: base, bytesPerRow: row, bytesPerImage: row * table.size)
        }
        let side = Float(table.size)
        let parameters = Parameters(
            domainMin: SIMD4(table.domainMin, 0), domainScale: SIMD4(1 / (table.domainMax - table.domainMin), 0),
            values: SIMD4(min(intensity, 1), (side - 1) / side, 0.5 / side, 0))
        lock.withLock { lut = Loaded(texture: texture, parameters: parameters) }
    }

    /// The frame with the LUT on it, or the same buffer when there is none.
    public func render(_ source: CVPixelBuffer) throws -> CVPixelBuffer {
        guard let lut = lock.withLock({ lut }) else { return source }
        let format = CVPixelBufferGetPixelFormatType(source)
        guard format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange else {
            throw LUTRendererError.unsupportedPixelFormat(format)
        }
        let output = try makeOutput(width: CVPixelBufferGetWidth(source), height: CVPixelBufferGetHeight(source))
        CVBufferPropagateAttachments(source, output)
        let lumaIn = try texture(source, plane: 0, writable: false)
        let chromaIn = try texture(source, plane: 1, writable: false)
        let lumaOut = try texture(output, plane: 0, writable: true)
        let chromaOut = try texture(output, plane: 1, writable: true)
        guard let commands = queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else {
            throw LUTRendererError.failed("command buffer")
        }
        var parameters = lut.parameters
        encoder.setComputePipelineState(pipeline)
        for (index, plane) in [lumaIn, chromaIn, lumaOut, chromaOut].enumerated() {
            encoder.setTexture(CVMetalTextureGetTexture(plane), index: index)
        }
        encoder.setTexture(lut.texture, index: 4)
        encoder.setBytes(&parameters, length: MemoryLayout<Parameters>.stride, index: 0)
        // One thread per chroma sample: a 2x2 block of pixels.
        let width = pipeline.threadExecutionWidth
        let group = MTLSize(width: width, height: pipeline.maxTotalThreadsPerThreadgroup / width, depth: 1)
        let columns = CVPixelBufferGetWidthOfPlane(source, 1)
        let rows = CVPixelBufferGetHeightOfPlane(source, 1)
        encoder.dispatchThreadgroups(
            MTLSize(
                width: (columns + group.width - 1) / group.width,
                height: (rows + group.height - 1) / group.height, depth: 1),
            threadsPerThreadgroup: group)
        encoder.endEncoding()
        commands.commit()
        // The texture wrappers must live until the GPU is done.
        withExtendedLifetime((lumaIn, chromaIn, lumaOut, chromaOut)) { commands.waitUntilCompleted() }
        if let error = commands.error { throw LUTRendererError.failed(error.localizedDescription) }
        return output
    }

    private func makeOutput(width: Int, height: Int) throws -> CVPixelBuffer {
        if pool == nil || poolSize != (width, height) {
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
                kCVPixelBufferIOSurfacePropertiesKey: [String: Any](),
                kCVPixelBufferMetalCompatibilityKey: true,
            ]
            var created: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &created)
            pool = created
            poolSize = (width, height)
        }
        var buffer: CVPixelBuffer?
        if let pool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) }
        guard let buffer else { throw LUTRendererError.failed("pixel buffer") }
        return buffer
    }

    private func texture(_ buffer: CVPixelBuffer, plane: Int, writable: Bool) throws -> CVMetalTexture {
        let usage: MTLTextureUsage = writable ? .shaderWrite : .shaderRead
        let attributes = [kCVMetalTextureUsage: usage.rawValue] as CFDictionary
        var texture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            nil, cache, buffer, attributes, plane == 0 ? .r8Unorm : .rg8Unorm,
            CVPixelBufferGetWidthOfPlane(buffer, plane), CVPixelBufferGetHeightOfPlane(buffer, plane), plane, &texture)
        guard status == kCVReturnSuccess, let texture else {
            throw LUTRendererError.failed("plane \(plane): \(status)")
        }
        return texture
    }

    private static let shader = """
        #include <metal_stdlib>
        using namespace metal;

        struct Parameters { float4 domainMin; float4 domainScale; float4 values; };

        kernel void applyLUT(
            texture2d<float, access::read> lumaIn [[texture(0)]],
            texture2d<float, access::read> chromaIn [[texture(1)]],
            texture2d<float, access::write> lumaOut [[texture(2)]],
            texture2d<float, access::write> chromaOut [[texture(3)]],
            texture3d<float, access::sample> lut [[texture(4)]],
            constant Parameters &p [[buffer(0)]],
            uint2 at [[thread_position_in_grid]])
        {
            if (at.x >= chromaIn.get_width() || at.y >= chromaIn.get_height()) return;
            constexpr sampler linear(coord::normalized, address::clamp_to_edge, filter::linear);
            float2 c = (chromaIn.read(at).rg * 255.0 - 128.0) / 224.0;
            float3 offset = float3(1.5748 * c.y, -0.187324 * c.x - 0.468124 * c.y, 1.8556 * c.x);
            float2 sum = float2(0.0);
            for (uint i = 0; i < 4; i++) {
                uint2 pixel = at * 2 + uint2(i & 1, i >> 1);
                pixel = min(pixel, uint2(lumaIn.get_width() - 1, lumaIn.get_height() - 1));
                float y = (lumaIn.read(pixel).r * 255.0 - 16.0) / 219.0;
                float3 rgb = saturate(y + offset);
                float3 position = saturate((rgb - p.domainMin.xyz) * p.domainScale.xyz);
                float3 graded = lut.sample(linear, position * p.values.y + p.values.z).rgb;
                rgb = mix(rgb, graded, p.values.x);
                float outY = dot(rgb, float3(0.2126, 0.7152, 0.0722));
                sum += float2((rgb.b - outY) / 1.8556, (rgb.r - outY) / 1.5748);
                lumaOut.write(float4((outY * 219.0 + 16.0) / 255.0), pixel);
            }
            chromaOut.write(float4((sum / 4.0 * 224.0 + 128.0) / 255.0, 0.0, 0.0), at);
        }
        """
}
