import CoreVideo
import Foundation
import Testing

@testable import CutmanCamera

/// The tones of before given to a picture of now, without a GPU.
struct ToneMatchTests {
    private let before = SensorLight(exposure: 8, white: .one)

    private func change(_ exposure: Double) -> LightChange {
        LightChange(start: before, now: SensorLight(exposure: exposure, white: .one))
    }

    /// Every channel the same: `value` for every point of a scene from dark to
    /// bright.
    private func scene(_ value: (Float) -> Float) -> ToneHistogram {
        var made = ToneHistogram()
        for step in 0..<200 {
            let bin = Int((value(0.1 + 0.6 * Float(step) / 199) * 255).rounded())
            for channel in 0..<3 { made.counts[channel * 256 + bin] += 1 }
        }
        return made
    }

    private func at(_ curves: ToneCurves?, _ value: Float) -> Float { curves?.values[Int((value * 255).rounded())] ?? value }

    @Test func theSameTonesAreLeftAlone() {
        let curves = ToneCurves(from: scene { $0 }, to: scene { $0 })
        for value in [0.12, 0.3, 0.5, 0.68] as [Float] { #expect(abs(at(curves, value) - value) < 0.01) }
    }

    /// Never down again: two tones do not change places, nor leave 0...1.
    @Test func theyKeepTheirOrder() {
        let curves = ToneCurves(from: scene { min(1, $0 * 1.8) }, to: scene { $0 * $0 })
        for channel in 0..<3 {
            let curve = curves.values[channel * 256..<(channel + 1) * 256]
            #expect(zip(curve, curve.dropFirst()).allSatisfy { $0 <= $1 + 1e-5 })
            #expect(curve.allSatisfy { $0 >= 0 && $0 <= 1.0001 })
        }
    }

    /// Black, white, one tone only, nothing at all.
    @Test func thePicturesWithNothingInThem() {
        for (now, wanted) in [(0, 0.5), (1, 0.5), (0.5, 0), (0.5, 1), (1, 1), (0, 0)] as [(Float, Float)] {
            let curves = ToneCurves(from: scene { _ in now }, to: scene { _ in wanted })
            #expect(curves.values.allSatisfy { $0.isFinite })
            #expect(abs(at(curves, now) - wanted) < 0.05, "\(now): \(at(curves, now)), not \(wanted)")
        }
        #expect(ToneCurves(from: ToneHistogram(), to: ToneHistogram()) == .identity)
    }

    /// The finger goes up and down for ever: the left does not wander off.
    @Test func aLongSlide() {
        var keeper = ToneKeeper()
        #expect(keeper.see(scene { $0 }, change(8)) == nil)
        for step in 1...600 {
            let stops = sin(Float(step) / 15) * 2
            let lifted: (Float) -> Float = { min(1, pow($0, pow(1.25, -stops))) }
            let curves = keeper.see(scene(lifted), change(8 * pow(2, Double(stops))))
            guard abs(stops) > 0.1 else { continue }
            for value in [0.2, 0.4, 0.6] as [Float] {
                #expect(abs(at(curves, lifted(value)) - value) < 0.03, "\(step): \(at(curves, lifted(value)))")
            }
        }
    }

    /// The iPhone's own tones go on moving for a while after the finger.
    @Test func theTonesThatArriveLater() {
        var keeper = ToneKeeper()
        _ = keeper.see(scene { $0 }, change(8))
        var curves: ToneCurves?
        for step in 0..<15 {
            let late: (Float) -> Float = { $0 * (0.5 + Float(step) * 0.02) }
            curves = keeper.see(scene(late), change(4))
            #expect(abs(at(curves, late(0.4)) - 0.4) < 0.02)
        }
        for _ in 0..<30 { curves = keeper.see(scene { $0 * 0.78 }, change(4)) }
        #expect(keeper.see(scene { $0 * 0.6 }, change(4)) == curves, "now it is the scene")
        #expect(keeper.see(scene { $0 }, change(8)) == nil, "back where it was")
    }

    /// Before the first change the left is the frame of now, wherever the
    /// phone is pointed.
    @Test func itStartsFromTheLastFrameBefore() {
        var keeper = ToneKeeper()
        for step in 0..<60 { #expect(keeper.see(scene { $0 * (1 - Float(step) / 100) }, change(8)) == nil) }
        let curves = keeper.see(scene { $0 * 0.8 }, change(16))
        #expect(abs(at(curves, 0.32) - 0.4 * 0.41) < 0.02)
    }

    @Test func theTonesOfAFrame() throws {
        let rgb = SIMD3<Float>(0.6, 0.3, 0.2)
        for buffer in [
            try frame(rgb, width: 640, height: 360),
            try logFrame(rgb, format: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange), try hlgFrame(rgb),
            try logFrame(rgb, format: kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange),
        ] {
            let seen = try #require(ToneHistogram(buffer))
            for channel in 0..<3 {
                let part = Array(seen.counts[channel * 256..<(channel + 1) * 256])
                #expect(part.reduce(0, +) == Float(64 * 36))
                let mean = part.enumerated().reduce(Float(0)) { $0 + Float($1.offset) * $1.element } / Float(64 * 36) / 255
                #expect(abs(mean - rgb[channel]) < 0.01, "\(channel): \(mean)")
            }
        }
    }
}
