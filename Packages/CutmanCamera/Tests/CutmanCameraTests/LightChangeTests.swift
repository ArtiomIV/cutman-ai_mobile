import Testing

@testable import CutmanCamera

/// How much light there was before, over how much there is now.
struct LightChangeTests {
    private func light(_ iso: Double, _ shutter: Double, _ white: SIMD3<Double> = [2, 1, 1.5]) -> SensorLight {
        SensorLight(exposure: iso * shutter, white: white)
    }

    @Test func theRatios() throws {
        let start = light(400, 1 / 50)
        // One stop more of ISO, one stop less of shutter, both together.
        #expect(LightChange(start: start, now: light(800, 1 / 50)).gain(isTenBit: false) == [0.5, 0.5, 0.5])
        #expect(LightChange(start: start, now: light(400, 1 / 100)).gain(isTenBit: false) == [2, 2, 2])
        #expect(LightChange(start: start, now: light(800, 1 / 100)).gain(isTenBit: false) == .one)
        // The white, channel by channel, and with an ISO that moves as well.
        let warm = LightChange(start: start, now: light(400, 1 / 50, [1, 1, 3]))
        #expect(warm.gain(isTenBit: false) == [2, 1, 0.5])
        let both = LightChange(start: start, now: light(800, 1 / 50, [1, 1, 3]))
        #expect(both.gain(isTenBit: false) == [1, 0.5, 0.25])
    }

    /// The sensor never gives twice the same number: that is no change.
    @Test func nothingChanged() {
        let start = light(400, 1 / 50)
        #expect(LightChange(start: start, now: start).gain(isTenBit: false) == .one)
        #expect(LightChange(start: start, now: light(402, 1 / 50)).gain(isTenBit: true) == .one)
        #expect(LightChange(start: start, now: light(410, 1 / 50)).gain(isTenBit: true) != .one)
    }

    /// Brighter only up to a point, one stop more in Log; darker always.
    @Test func howFarItGoes() {
        let start = light(3200, 1 / 50)
        let limits: [(iso: Double, standard: Float, log: Float)] = [
            (800, 4, 4), (400, 8, 8), (200, 8, 16), (50, 8, 16), (102_400, 1 / 32, 1 / 32),
        ]
        for (iso, standard, log) in limits {
            let change = LightChange(start: start, now: light(iso, 1 / 50))
            #expect(change.gain(isTenBit: false) == SIMD3(repeating: standard), "ISO \(iso)")
            #expect(change.gain(isTenBit: true) == SIMD3(repeating: log), "ISO \(iso), Log")
        }
        // The three channels stop together: the colours do not turn.
        let warm = LightChange(start: start, now: light(200, 1 / 50, [1, 1, 3]))
        #expect(warm.gain(isTenBit: false) == [8, 4, 2])
        #expect(warm.gain(isTenBit: true) == [16, 8, 4])
    }

    @Test func whatIsNotKnown() {
        let start = light(400, 1 / 50)
        let unknown = [
            light(0, 1 / 50), light(400, .nan), light(400, .infinity), light(400, 1 / 50, [0, 1, 1]),
            light(400, 1 / 50, [1, .nan, 1]),
        ]
        for bad in unknown {
            #expect(LightChange(start: start, now: bad).gain(isTenBit: true) == nil)
            #expect(LightChange(start: bad, now: start).gain(isTenBit: true) == nil)
        }
    }
}
