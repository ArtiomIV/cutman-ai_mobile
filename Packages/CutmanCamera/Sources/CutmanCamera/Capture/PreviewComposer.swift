import CoreVideo
import Foundation
import Metal

/// What the screen shows besides the frame of the file. Never in the file.
public struct PreviewSetup: Sendable, Equatable {
    public enum Split: Sendable, Equatable {
        case off
        /// Left without the LUT in use, right with it; both live.
        case lut
        /// Left as the sensor gives it, right with a table that is not saved.
        case candidate(CubeLUT, intensity: Float)
        /// Left the light of before a change, right that of now. Both live: the
        /// left is made from the same frame (`LightChange`). Never while
        /// recording.
        case before
    }

    /// Clockwise degrees at which the screen shows the frame: it decides where
    /// the left is.
    public var rotation = 90
    public var split = Split.off
    /// Green on what is sharp.
    public var peaking = false
    /// Stripes where the sensor is at its limit.
    public var zebra = false

    public init() {}

    /// The screen gets the very frame of the file: no work at all.
    var isPlain: Bool { split == .off && !hasAids }
    var hasAids: Bool { peaking || zebra }
    /// It is drawn from the picture without the LUT as well.
    var needsOriginal: Bool { hasAids || (split != .off && split != .before) }
}

/// Where the left of the screen is on the sensor's frame.
struct ScreenAxis: Equatable {
    /// `x` on the screen (0...1) = dot(direction, point of the frame) + offset.
    var direction: SIMD2<Float>
    var offset: Float

    /// The same turns as `PreviewGeometry.sensorPoint`, the other way.
    init(rotation: Int) {
        switch ((rotation % 360) + 360) % 360 {
        case 90: (direction, offset) = (SIMD2(0, -1), 1)
        case 180: (direction, offset) = (SIMD2(-1, 0), 1)
        case 270: (direction, offset) = (SIMD2(0, 1), 0)
        default: (direction, offset) = (SIMD2(1, 0), 0)
        }
    }

    func isLeft(_ point: SIMD2<Float>) -> Bool { (point * direction).sum() + offset < 0.5 }
}

/// Draws comparisons and aids on a copy of the frame, for the screen only.
///
/// The frames' queue never waits for it: one pass at a time, and a frame that
/// finds the pass before still running is not shown. `submit` is called from
/// one queue (the frames'); `set` from any.
final class PreviewComposer: @unchecked Sendable {
    // @unchecked: `state` is touched only under `lock`; `textures`, `pool`
    // and `holdsMemory` only inside `submit`, on the frames' queue.
    enum Outcome: Equatable {
        /// Nothing to draw: show the frame itself.
        case plain
        /// It will be delivered.
        case taken
        /// The pass before is not over: this frame is not shown.
        case skipped
    }

    /// What the left half of `.before` is made from.
    struct Before {
        var change: LightChange
        /// As the sensor gave it, also in Log. Only read.
        var source: CVPixelBuffer
        /// The one in use: it comes after the light, as on the right.
        var lut: LoadedLUT?
    }

    private struct State {
        var setup = PreviewSetup()
        var candidate: LoadedLUT?
        /// Of the left of `.before`: the last one known; at first the light is
        /// still that of before.
        var gain = SIMD3<Float>.one
        /// Brightness of the halves of `.before`, 0...1, for every stop of
        /// change: the left should always be that of 0.
        var measured: [Int: SIMD2<Float>] = [:]
        var isBusy = false
        var passes = 0
        var failures = 0
    }

    /// Same layout as in the shader.
    private struct Parameters {
        /// xy = direction, z = offset of `ScreenAxis`.
        var axis: SIMD4<Float>
        /// x = split (0 none, 1 without the LUT, 2 the left as it is, 3 the left
        /// in another light), y = candidate, z = peaking, w = zebra.
        var mode: SIMD4<UInt32>
        /// x = peaking threshold, y = zebra threshold, z = stripe period in
        /// chroma samples, w = reach of the peaking in pixels.
        var tuning: SIMD4<Float>
        /// xyz = what the light of the left is multiplied by.
        var gain: SIMD4<Float>
    }

    /// Difference of brightness (0...1) between two near pixels: noise stays
    /// under it, a sharp edge does not.
    static let peakingThreshold: Float = 0.14
    /// Brightness from which detail is lost, before the LUT.
    static let zebraThreshold: Float = 0.97
    /// From here to white, in all three channels, light is taken for burnt: how
    /// much there was is not known, and a lamp must not become grey. One alone at
    /// the top is a colour, a red glove or skin under the lamps.
    static let burntThreshold: Float = 0.95

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
    private let textures: FrameTextures
    /// Bound where the shader does not read: something must be.
    private let identity: LoadedLUT
    private let lock = NSLock()
    private var state = State()
    private var pool = FramePool()
    /// Buffers and textures of the passes, not yet given back.
    private(set) var holdsMemory = false
    /// Tests keep the passes from ending with this.
    var gate: DispatchGroup?

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw LUTRendererError.noMetal
        }
        let library = try device.makeLibrary(source: Self.shader, options: nil)
        guard let function = library.makeFunction(name: "composePreview") else {
            throw LUTRendererError.failed("shader")
        }
        self.device = device
        self.queue = queue
        pipeline = try device.makeComputePipelineState(function: function)
        textures = try FrameTextures(device: device)
        identity = try LoadedLUT(CubeLUT(size: 2) { $0 }, intensity: 1, device: device)
    }

    /// Passes done, for the tests and the statistics.
    var passes: Int { lock.withLock { state.passes } }
    /// Times the memory was given back.
    var flushes: Int { textures.flushes }
    /// Frames shown without what was asked.
    var failures: Int { lock.withLock { state.failures } }
    /// For the diary: left and right of the last `.before`, by stops of change.
    var measured: [Int: SIMD2<Float>] { lock.withLock { state.measured } }
    /// Nothing asked: the frame is shown as it is.
    var isPlain: Bool { lock.withLock { state.setup.isPlain } }
    /// Whoever routes must give the picture without the LUT too.
    var needsOriginal: Bool { lock.withLock { state.setup.needsOriginal } }

    /// From the next frame on.
    func set(_ setup: PreviewSetup) throws {
        var loaded: LoadedLUT?
        if case .candidate(let table, let intensity) = setup.split {
            let before = lock.withLock { state.candidate }
            loaded =
                before?.table == table
                ? before?.with(intensity: intensity) : try LoadedLUT(table, intensity: intensity, device: device)
        }
        lock.withLock {
            if setup.split != .before || state.setup.split != .before { state.gain = .one }
            if setup.split == .before, state.setup.split != .before { state.measured = [:] }
            state.candidate = loaded
            state.setup = setup
        }
    }

    /// - Parameters:
    ///   - original: as the sensor gave it, or `shown` when nothing needs it
    ///     (`needsOriginal`). Only read.
    ///   - shown: the same with the LUT in use, or the same buffer. Only read:
    ///     it may be on its way to the file.
    ///   - before: for `.before`; `nil` = not known yet.
    ///   - deliver: the picture for the screen, on a queue of Metal's.
    func submit(
        original: CVPixelBuffer, shown: CVPixelBuffer, isRecording: Bool, before: Before? = nil,
        deliver: @escaping @Sendable (Unchecked<CVPixelBuffer>) -> Void
    ) -> Outcome {
        let (now, isBusy) = lock.withLock { () -> (State, Bool) in
            // A recording always shows what it records: the half of before
            // goes, and does not come back when it ends.
            if isRecording, state.setup.split == .before { state.setup.split = .off }
            if state.setup.split == .before, let before {
                state.gain = before.change.gain(isTenBit: CameraCurve.isTenBit(before.source)) ?? state.gain
            }
            return (state, state.isBusy)
        }
        guard !now.setup.isPlain else {
            // Once, and not under a pass that is still running.
            if holdsMemory, !isBusy {
                pool.empty()
                textures.flush()
                holdsMemory = false
            }
            return .plain
        }
        guard !isBusy else { return .skipped }
        if now.setup.split == .before, now.gain == .one, now.measured[0] == nil {
            measure(shown, stops: 0, rotation: now.setup.rotation)
        }
        // Nothing changed yet: the two halves are the frame itself.
        if now.setup.split == .before, now.gain == .one, !now.setup.hasAids { return .plain }
        holdsMemory = true
        do {
            try pass(now, original, shown, before, deliver)
            return .taken
        } catch {
            lock.withLock { state.failures += 1 }
            return .plain
        }
    }

    private func pass(
        _ now: State, _ original: CVPixelBuffer, _ shown: CVPixelBuffer, _ before: Before?,
        _ deliver: @escaping @Sendable (Unchecked<CVPixelBuffer>) -> Void
    ) throws {
        for frame in [original, shown] {
            let format = CVPixelBufferGetPixelFormatType(frame)
            guard format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange else {
                throw LUTRendererError.unsupportedPixelFormat(format)
            }
        }
        guard let commands = queue.makeCommandBuffer() else { throw LUTRendererError.failed("command buffer") }
        let output = try pool.buffer(like: shown)
        // Everything the GPU reads or writes, alive until it is done.
        var used: [CVMetalTexture] = []
        func planes(_ buffer: CVPixelBuffer, writable: Bool = false) throws -> [MTLTexture] {
            try (0...1).map { plane in
                let wrapped = try textures.texture(buffer, plane: plane, writable: writable)
                used.append(wrapped)
                guard let texture = CVMetalTextureGetTexture(wrapped) else {
                    throw LUTRendererError.failed("plane \(plane)")
                }
                return texture
            }
        }
        let shownPlanes = try planes(shown)
        // The light of before goes on the frame of the sensor, then the LUT.
        let relit = now.setup.split == .before && now.gain != .one ? before : nil
        let beforePlanes = try relit.map { try planes($0.source) } ?? shownPlanes
        let bound = try planes(original) + shownPlanes + beforePlanes + planes(output, writable: true)
        guard let encoder = commands.makeComputeCommandEncoder() else { throw LUTRendererError.failed("encoder") }
        let look = now.candidate ?? relit?.lut ?? identity.with(intensity: 0)
        encoder.setComputePipelineState(pipeline)
        for (index, texture) in bound.enumerated() { encoder.setTexture(texture, index: index) }
        encoder.setTexture(look.texture, index: bound.count)
        var parameters = Self.parameters(now, height: CVPixelBufferGetHeight(shown))
        if relit != nil { (parameters.mode.x, parameters.gain) = (3, SIMD4(now.gain, 0)) }
        encoder.set(look.parameters, index: 0)
        encoder.set(parameters, index: 1)
        encoder.set(LUTRenderer.Reading(relit.map { CameraCurve($0.source) } ?? .rec709), index: 2)
        encoder.dispatch(pipeline, over: shown)
        encoder.endEncoding()

        lock.withLock { state.isBusy = true }
        let held = Unchecked((used, original, shown, relit?.source))
        let made = Unchecked(output)
        let gate = gate
        let change = relit.map { _ in Int(log2(now.gain.y).rounded()) }
        commands.addCompletedHandler { [self] commands in
            let failed = commands.error != nil
            // Zero is the picture with no change at all.
            if !failed, let change, change != 0 { measure(made.value, stops: change, rotation: now.setup.rotation) }
            let done: @Sendable () -> Void = {
                withExtendedLifetime(held) {}
                self.finished(failed: failed)
                deliver(failed ? Unchecked(held.value.2) : made)
            }
            if let gate {
                gate.notify(queue: .global(), execute: done)
            } else {
                done()
            }
        }
        commands.commit()
    }

    /// A few hundred points: nothing next to a frame. Only read.
    private func measure(_ picture: CVPixelBuffer, stops: Int, rotation: Int) {
        guard CVPixelBufferLockBaseAddress(picture, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(picture, 0) else { return }
        let row = CVPixelBufferGetBytesPerRowOfPlane(picture, 0)
        let (width, height) = (CVPixelBufferGetWidthOfPlane(picture, 0), CVPixelBufferGetHeightOfPlane(picture, 0))
        let axis = ScreenAxis(rotation: rotation)
        let (columns, rows) = (32, 18)
        var sum = SIMD2<Float>.zero
        for y in 0..<rows {
            for x in 0..<columns {
                let point = SIMD2((Float(x) + 0.5) / Float(columns), (Float(y) + 0.5) / Float(rows))
                let code = base.load(
                    fromByteOffset: Int(point.y * Float(height)) * row + Int(point.x * Float(width)), as: UInt8.self)
                sum[axis.isLeft(point) ? 0 : 1] += (Float(code) - 16) / 219
            }
        }
        let means = sum / Float(columns * rows / 2)
        lock.withLock { state.measured[stops] = means }
    }

    private func finished(failed: Bool) {
        lock.withLock {
            state.isBusy = false
            state.passes += 1
            if failed { state.failures += 1 }
        }
    }

    private static func parameters(_ now: State, height: Int) -> Parameters {
        let axis = ScreenAxis(rotation: now.setup.rotation)
        let split: UInt32 =
            switch now.setup.split {
            case .off: 0
            case .lut, .candidate: 1
            case .before: 2
            }
        return Parameters(
            axis: SIMD4(axis.direction.x, axis.direction.y, axis.offset, 0),
            mode: SIMD4(split, now.candidate == nil ? 0 : 1, now.setup.peaking ? 1 : 0, now.setup.zebra ? 1 : 0),
            // Lines as thick on the screen at 4K and at 1080p.
            tuning: SIMD4(
                peakingThreshold, zebraThreshold, max(4, Float(height / 90)), max(1, (Float(height) / 1080).rounded())),
            gain: .one)
    }

    /// The colour of the candidate and of the light of before is the same sum
    /// as in `LUTRenderer`: tests compare them.
    private static let shader = """
        #include <metal_stdlib>
        using namespace metal;
        \(WideLight.shader)

        struct Look { float4 domainMin; float4 domainScale; float4 values; };
        struct Parameters { float4 axis; uint4 mode; float4 tuning; float4 gain; };
        struct Reading { float4 codes; float4 matrix; uint curve; };

        // A picture as it would be with `gain` times the light, before any LUT.
        static float3 relit(float3 v, float3 gain, uint curve) {
            if (curve != 0) {
                // White in HLG is almost two stops over paper: what is burnt
                // comes down by itself as below, only without the colour of
                // the gains. The Log goes much further up.
                if (curve == \(CameraCurve.hlg.rawValue)) {
                    float burnt = smoothstep(\(burntThreshold), 1.0, min3(v.r, v.g, v.b));
                    gain = mix(gain, float3(max3(gain.r, gain.g, gain.b)), burnt);
                }
                return lightToRec709(cameraToLight(v, curve) * gain, curve);
            }
            float3 light = select(pow((v + 0.099) / 1.099, 1.0 / 0.45), v / 4.5, v < 0.081);
            float burnt = smoothstep(\(burntThreshold), 1.0, min3(v.r, v.g, v.b));
            // Two stops over white at most: with a bigger change what is burnt
            // is no lamp any more, and comes down with the rest.
            light *= mix(gain, float3(min(1.0, 4.0 * max3(gain.r, gain.g, gain.b))), burnt);
            return saturate(select(1.099 * pow(light, 0.45) - 0.099, 4.5 * light, light < 0.018));
        }

        kernel void composePreview(
            texture2d<float, access::read> lumaOriginal [[texture(0)]],
            texture2d<float, access::read> chromaOriginal [[texture(1)]],
            texture2d<float, access::read> lumaShown [[texture(2)]],
            texture2d<float, access::read> chromaShown [[texture(3)]],
            texture2d<float, access::read> lumaBefore [[texture(4)]],
            texture2d<float, access::read> chromaBefore [[texture(5)]],
            texture2d<float, access::write> lumaOut [[texture(6)]],
            texture2d<float, access::write> chromaOut [[texture(7)]],
            texture3d<float, access::sample> lut [[texture(8)]],
            constant Look &look [[buffer(0)]],
            constant Parameters &p [[buffer(1)]],
            constant Reading &r [[buffer(2)]],
            uint2 at [[thread_position_in_grid]])
        {
            uint2 size = uint2(chromaOut.get_width(), chromaOut.get_height());
            if (at.x >= size.x || at.y >= size.y) return;
            int2 last = int2(lumaOut.get_width() - 1, lumaOut.get_height() - 1);
            int2 pixels[4];
            for (uint i = 0; i < 4; i++) pixels[i] = min(int2(at * 2 + uint2(i & 1, i >> 1)), last);

            float2 uv = (float2(at) + 0.5) / float2(size);
            bool left = p.mode.x != 0 && dot(uv, p.axis.xy) + p.axis.z < 0.5;
            if (left && p.mode.x == 2) {
                for (uint i = 0; i < 4; i++) lumaOut.write(lumaBefore.read(uint2(pixels[i])), uint2(pixels[i]));
                chromaOut.write(chromaBefore.read(at), at);
                return;
            }
            // The frame of now as the sensor gave it, in the light of before.
            if (left && p.mode.x == 3) {
                bool is422 = chromaBefore.get_height() == lumaBefore.get_height();
                constexpr sampler linear(coord::normalized, address::clamp_to_edge, filter::linear);
                float2 sum = float2(0.0);
                for (uint i = 0; i < 4; i++) {
                    uint2 pixel = uint2(pixels[i]);
                    float2 c = chromaBefore.read(uint2(at.x, is422 ? pixel.y : at.y)).rg;
                    c = (c * r.codes.x - r.codes.y * 8.0) / r.codes.w;
                    float y = (lumaBefore.read(pixel).r * r.codes.x - r.codes.y) / r.codes.z;
                    float3 rgb = saturate(
                        y + float3(r.matrix.x * c.y, -r.matrix.y * c.x - r.matrix.z * c.y, r.matrix.w * c.x));
                    rgb = relit(rgb, p.gain.xyz, r.curve);
                    float3 position = saturate((rgb - look.domainMin.xyz) * look.domainScale.xyz);
                    float3 graded = lut.sample(linear, position * look.values.y + look.values.z).rgb;
                    rgb = mix(rgb, graded, look.values.x);
                    float outY = dot(rgb, float3(0.2126, 0.7152, 0.0722));
                    sum += float2((rgb.b - outY) / 1.8556, (rgb.r - outY) / 1.5748);
                    lumaOut.write(float4((outY * 219.0 + 16.0) / 255.0), pixel);
                }
                chromaOut.write(float4((sum / 4.0 * 224.0 + 128.0) / 255.0, 0.0, 0.0), at);
                return;
            }

            float4 luma;
            float4 chroma;
            if (!left && p.mode.y != 0) {
                constexpr sampler linear(coord::normalized, address::clamp_to_edge, filter::linear);
                float2 c = (chromaOriginal.read(at).rg * 255.0 - 128.0) / 224.0;
                float3 offset = float3(1.5748 * c.y, -0.187324 * c.x - 0.468124 * c.y, 1.8556 * c.x);
                float2 sum = float2(0.0);
                for (uint i = 0; i < 4; i++) {
                    float y = (lumaOriginal.read(uint2(pixels[i])).r * 255.0 - 16.0) / 219.0;
                    float3 rgb = saturate(y + offset);
                    float3 position = saturate((rgb - look.domainMin.xyz) * look.domainScale.xyz);
                    float3 graded = lut.sample(linear, position * look.values.y + look.values.z).rgb;
                    rgb = mix(rgb, graded, look.values.x);
                    float outY = dot(rgb, float3(0.2126, 0.7152, 0.0722));
                    sum += float2((rgb.b - outY) / 1.8556, (rgb.r - outY) / 1.5748);
                    luma[i] = (outY * 219.0 + 16.0) / 255.0;
                }
                chroma = float4((sum / 4.0 * 224.0 + 128.0) / 255.0, 0.0, 0.0);
            } else if (left || p.mode.y != 0) {
                for (uint i = 0; i < 4; i++) luma[i] = lumaOriginal.read(uint2(pixels[i])).r;
                chroma = chromaOriginal.read(at);
            } else {
                for (uint i = 0; i < 4; i++) luma[i] = lumaShown.read(uint2(pixels[i])).r;
                chroma = chromaShown.read(at);
            }

            bool sharp = false;
            if (p.mode.z != 0) {
                int reach = int(p.tuning.w);
                for (uint i = 0; i < 4; i++) {
                    int2 q = pixels[i];
                    float across = lumaOriginal.read(uint2(min(q.x + reach, last.x), q.y)).r
                        - lumaOriginal.read(uint2(max(q.x - reach, 0), q.y)).r;
                    float down = lumaOriginal.read(uint2(q.x, min(q.y + reach, last.y))).r
                        - lumaOriginal.read(uint2(q.x, max(q.y - reach, 0))).r;
                    sharp = sharp || max(abs(across), abs(down)) * 255.0 / 219.0 > p.tuning.x;
                }
            }
            if (sharp) {
                // Green: 0.1, 1, 0.3.
                luma = float4((0.758 * 219.0 + 16.0) / 255.0);
                chroma = float4((float2(-0.247, -0.418) * 224.0 + 128.0) / 255.0, 0.0, 0.0);
            } else if (p.mode.w != 0) {
                float level = 0.0;
                for (uint i = 0; i < 4; i++) level += lumaOriginal.read(uint2(pixels[i])).r / 4.0;
                uint period = uint(p.tuning.z);
                if ((level * 255.0 - 16.0) / 219.0 >= p.tuning.y && (at.x + at.y) % period < period / 2) {
                    luma = float4((0.08 * 219.0 + 16.0) / 255.0);
                    chroma = float4(128.0 / 255.0);
                }
            }
            for (uint i = 0; i < 4; i++) lumaOut.write(float4(luma[i]), uint2(pixels[i]));
            chromaOut.write(chroma, at);
        }
        """
}
