import Metal
import Testing

@testable import CutmanCamera

struct AppleLogTests {
    /// The values the colour-science library checks its own version of the
    /// white paper with.
    @Test(arguments: [(0.0, 0.150476452300913), (0.18, 0.488272458526868), (1.0, 0.694552983055191)])
    func thePublishedValues(light: Double, value: Double) {
        #expect(abs(AppleLog.value(light) - value) < 1e-12)
        #expect(abs(AppleLog.light(value) - light) < 1e-12)
    }

    @Test func thereAndBack() {
        for step in 0...1000 {
            let value = Double(step) / 1000
            #expect(abs(AppleLog.value(AppleLog.light(value)) - value) < 1e-9)
        }
        #expect(AppleLog.value(-1) == 0)
    }

    private func grey(_ light: Double) -> SIMD3<Float> {
        AppleLog.rec709(SIMD3(repeating: Float(AppleLog.value(light))))
    }

    /// Below the knee it is ITU-R BT.709 itself: 1.099 L^0.45 - 0.099.
    @Test(arguments: [(0.0, 0.0), (0.01, 0.045), (0.18, 0.409008), (0.5, 0.705515)])
    func greysAreExact(light: Double, shown: Float) {
        #expect(abs(grey(light) - SIMD3(repeating: shown)).max() < 0.0005, "\(grey(light))")
    }

    /// A pure Rec.709 red at half light, brought to BT.2020 (ITU-R BT.2087).
    @Test func aRedOfRec709ComesBackRed() {
        let wide = [0.6274, 0.0691, 0.0164].map { Float(AppleLog.value($0 * 0.5)) }
        let seen = AppleLog.rec709(SIMD3(wide[0], wide[1], wide[2]))
        #expect(abs(seen - SIMD3(0.7055, 0, 0)).max() < 0.002, "\(seen)")
    }

    @Test func theLightsAreNotCut() {
        var last: Float = 0
        for step in 1...200 {
            let now = AppleLog.rec709(SIMD3(repeating: Float(step) / 200)).x
            #expect(now >= last && now <= 1)
            last = now
        }
        #expect(abs(last - 1) < 1e-6, "the brightest light is white")
        #expect((0.85...0.95).contains(grey(1).x), "white paper is under white: \(grey(1).x)")
    }

    /// The one of the GPU is this one, for every colour a frame can have.
    @Test func theShaderIsTheFormula() throws {
        let steps = (0...24).map { Float($0) / 24 }
        let colours = steps.flatMap { r in steps.flatMap { g in steps.map { SIMD3(r, g, $0) } } }
        let device = try #require(MTLCreateSystemDefaultDevice())
        let source = """
            #include <metal_stdlib>
            using namespace metal;
            \(WideLight.shader)
            kernel void convert(device float3 *colours [[buffer(0)]], uint i [[thread_position_in_grid]]) {
                colours[i] = cameraToRec709(colours[i], 1);
            }
            """
        let function = try #require(try device.makeLibrary(source: source, options: nil).makeFunction(name: "convert"))
        let length = colours.count * MemoryLayout<SIMD3<Float>>.stride
        let buffer = try #require(device.makeBuffer(bytes: colours, length: length, options: .storageModeShared))
        let commands = try #require(device.makeCommandQueue()?.makeCommandBuffer())
        let encoder = try #require(commands.makeComputeCommandEncoder())
        encoder.setComputePipelineState(try device.makeComputePipelineState(function: function))
        encoder.setBuffer(buffer, offset: 0, index: 0)
        encoder.dispatchThreads(
            MTLSize(width: colours.count, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        let made = buffer.contents().assumingMemoryBound(to: SIMD3<Float>.self)
        let worst = colours.indices.map { abs(made[$0] - AppleLog.rec709(colours[$0])).max() }.max() ?? 1
        #expect(worst < 0.5 / 255, "\(worst * 255) levels")
    }
}
