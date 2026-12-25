import CoreVideo
import Foundation
import Metal

public enum LUTRendererError: Error, Sendable, Equatable {
    case noMetal
    case unsupportedPixelFormat(OSType)
    case failed(String)
}

/// Applies a LUT to the camera's frames: 4:2:0 video range in 8 bit, or Apple
/// Log in 10 bit (4:2:0 or 4:2:2), which is brought to Rec.709 in the same
/// pass. Out: 8-bit 4:2:0 Rec.709, for the screen and for the file.
///
/// `render` is called from one queue (the frames'); `setLUT` from any.
public final class LUTRenderer: @unchecked Sendable {
    // @unchecked: `lut` is touched only under `lock`; `pool` and `textures`
    // only inside `render`, on the frames' queue.

    /// How to read the codes and the colours. Same layout as in the shader.
    struct Reading {
        /// Codes from 0...1; zero and range of the light; range of the colour.
        var codes: SIMD4<Float>
        /// R from Cr, G from Cb and from Cr, B from Cb.
        var matrix: SIMD4<Float>
        var isLog: UInt32

        static let rec709 = Reading(
            codes: SIMD4(255, 16, 219, 224), matrix: SIMD4(1.5748, 0.187324, 0.468124, 1.8556), isLog: 0)
        /// Ten bits at the top of sixteen; the matrix of BT.2020.
        static let appleLog = Reading(
            codes: SIMD4(65535.0 / 64, 64, 876, 896), matrix: SIMD4(1.4746, 0.16455, 0.57135, 1.8814), isLog: 1)
    }

    /// The camera gives 10 bit only for Apple Log.
    static func isLog(_ frame: CVPixelBuffer) -> Bool {
        [kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange]
            .contains(CVPixelBufferGetPixelFormatType(frame))
    }

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
    private let textures: FrameTextures
    /// For a Log without a LUT.
    private let none: LoadedLUT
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
        none = try LoadedLUT(CubeLUT(size: 2) { $0 }, intensity: 0, device: device)
        pipeline = try device.makeComputePipelineState(function: function)
    }

    var hasLUT: Bool { current != nil }
    /// The one in use, for the preview.
    var current: LoadedLUT? { lock.withLock { lut } }

    /// `nil` = «Nessuno»: the frames pass through untouched, or are only
    /// converted from the Log.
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

    /// The frame with the LUT on it, or the same buffer when there is nothing
    /// to do.
    /// - Parameter withLUT: false = as the sensor saw it.
    public func render(_ source: CVPixelBuffer, withLUT: Bool = true) throws -> CVPixelBuffer {
        let isLog = Self.isLog(source)
        guard let lut = (withLUT ? lock.withLock { lut } : nil) ?? (isLog ? none : nil) else { return source }
        let format = CVPixelBufferGetPixelFormatType(source)
        guard isLog || format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange else {
            throw LUTRendererError.unsupportedPixelFormat(format)
        }
        let output = try pool.buffer(like: source)
        if isLog { Self.tagRec709(output) }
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
        var reading = isLog ? Reading.appleLog : .rec709
        encoder.setBytes(&reading, length: MemoryLayout<Reading>.stride, index: 1)
        encoder.dispatch(pipeline, over: output)
        encoder.endEncoding()
        commands.commit()
        // The texture wrappers must live until the GPU is done.
        withExtendedLifetime((lumaIn, chromaIn, lumaOut, chromaOut)) { commands.waitUntilCompleted() }
        if let error = commands.error { throw LUTRendererError.failed(error.localizedDescription) }
        return output
    }

    /// Not those of the Log: the file would say what the picture is not.
    private static func tagRec709(_ buffer: CVPixelBuffer) {
        CVBufferRemoveAllAttachments(buffer)
        for (key, value) in [
            (kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2),
            (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
        ] { CVBufferSetAttachment(buffer, key, value, .shouldPropagate) }
    }

    private static let shader = """
        #include <metal_stdlib>
        using namespace metal;
        \(AppleLog.shader)

        struct Parameters { float4 domainMin; float4 domainScale; float4 values; };
        struct Reading { float4 codes; float4 matrix; uint isLog; };

        kernel void applyLUT(
            texture2d<float, access::read> lumaIn [[texture(0)]],
            texture2d<float, access::read> chromaIn [[texture(1)]],
            texture2d<float, access::write> lumaOut [[texture(2)]],
            texture2d<float, access::write> chromaOut [[texture(3)]],
            texture3d<float, access::sample> lut [[texture(4)]],
            constant Parameters &p [[buffer(0)]],
            constant Reading &r [[buffer(1)]],
            uint2 at [[thread_position_in_grid]])
        {
            if (at.x >= chromaOut.get_width() || at.y >= chromaOut.get_height()) return;
            bool is422 = chromaIn.get_height() == lumaIn.get_height();
            constexpr sampler linear(coord::normalized, address::clamp_to_edge, filter::linear);
            float2 sum = float2(0.0);
            for (uint i = 0; i < 4; i++) {
                uint2 pixel = at * 2 + uint2(i & 1, i >> 1);
                pixel = min(pixel, uint2(lumaIn.get_width() - 1, lumaIn.get_height() - 1));
                float2 c = chromaIn.read(uint2(at.x, is422 ? pixel.y : at.y)).rg;
                c = (c * r.codes.x - r.codes.y * 8.0) / r.codes.w;
                float y = (lumaIn.read(pixel).r * r.codes.x - r.codes.y) / r.codes.z;
                float3 rgb = saturate(
                    y + float3(r.matrix.x * c.y, -r.matrix.y * c.x - r.matrix.z * c.y, r.matrix.w * c.x));
                if (r.isLog) rgb = appleLogToRec709(rgb);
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
