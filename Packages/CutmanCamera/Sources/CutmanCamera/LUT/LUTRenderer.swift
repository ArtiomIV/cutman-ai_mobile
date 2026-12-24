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
    // @unchecked: `lut` is touched only under `lock`; `pool` and `textures`
    // only inside `render`, on the frames' queue.
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
    private let textures: FrameTextures
    private let lock = NSLock()
    private var lut: LoadedLUT?
    private var pool = FramePool()

    public init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw LUTRendererError.noMetal
        }
        let library = try device.makeLibrary(source: Self.shader, options: nil)
        guard let function = library.makeFunction(name: "applyLUT") else {
            throw LUTRendererError.failed("shader")
        }
        self.device = device
        self.queue = queue
        textures = try FrameTextures(device: device)
        pipeline = try device.makeComputePipelineState(function: function)
    }

    /// `nil` = «Nessuno»: the frames pass through untouched.
    public func setLUT(_ table: CubeLUT?, intensity: Float = 1) throws {
        guard let table, intensity > 0 else {
            lock.withLock { lut = nil }
            return
        }
        if let same = lock.withLock({ lut }), same.table == table {
            lock.withLock { lut = same.with(intensity: intensity) }
            return
        }
        let loaded = try LoadedLUT(table, intensity: intensity, device: device)
        lock.withLock { lut = loaded }
    }

    /// The frame with the LUT on it, or the same buffer when there is none.
    public func render(_ source: CVPixelBuffer) throws -> CVPixelBuffer {
        guard let lut = lock.withLock({ lut }) else { return source }
        let format = CVPixelBufferGetPixelFormatType(source)
        guard format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange else {
            throw LUTRendererError.unsupportedPixelFormat(format)
        }
        let output = try pool.buffer(like: source)
        let lumaIn = try textures.texture(source, plane: 0, writable: false)
        let chromaIn = try textures.texture(source, plane: 1, writable: false)
        let lumaOut = try textures.texture(output, plane: 0, writable: true)
        let chromaOut = try textures.texture(output, plane: 1, writable: true)
        guard let commands = queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else {
            throw LUTRendererError.failed("command buffer")
        }
        var parameters = lut.parameters
        encoder.setComputePipelineState(pipeline)
        for (index, plane) in [lumaIn, chromaIn, lumaOut, chromaOut].enumerated() {
            encoder.setTexture(CVMetalTextureGetTexture(plane), index: index)
        }
        encoder.setTexture(lut.texture, index: 4)
        encoder.setBytes(&parameters, length: MemoryLayout<LoadedLUT.Parameters>.stride, index: 0)
        encoder.dispatch(pipeline, over: source)
        encoder.endEncoding()
        commands.commit()
        // The texture wrappers must live until the GPU is done.
        withExtendedLifetime((lumaIn, chromaIn, lumaOut, chromaOut)) { commands.waitUntilCompleted() }
        if let error = commands.error { throw LUTRendererError.failed(error.localizedDescription) }
        return output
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
