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

    /// The greys up to the brightest, and the colours Rec.709 has. At its
    /// edge, where a channel is cut to zero, the table is only near: it cannot
    /// have a corner between two of its points.
    private var samples: [SIMD3<Float>] {
        let steps = stride(from: Float(0.21), through: 0.69, by: 0.04)
        let colours = steps.flatMap { r in steps.flatMap { g in steps.map { SIMD3(r, g, $0) } } }
            .filter { AppleLog.rec709($0).min() > 0.15 }
        #expect(colours.count > 200)
        return colours + (13...99).map { SIMD3(repeating: Float($0) / 100) }
    }

    @Test func theTableIsTheFormula() {
        let table = AppleLog.table()
        for log in samples {
            let difference = abs(table.color(for: log) - AppleLog.rec709(log)).max()
            #expect(difference <= 3.0 / 255, "\(log): \(difference * 255)")
        }
    }

    /// Log → Rec.709 → LUT in one table, as in two.
    @Test(arguments: [Float(1), 0.4]) func withALUT(intensity: Float) {
        let lut = BuiltInLUT.contrast.table
        let table = AppleLog.table(lut: lut, intensity: intensity)
        for log in samples {
            let plain = AppleLog.rec709(log)
            let wanted = plain + (lut.color(for: plain) - plain) * intensity
            let difference = abs(table.color(for: log) - wanted).max()
            #expect(difference <= 3.0 / 255, "\(log): \(difference * 255)")
        }
        #expect(AppleLog.table(lut: lut, intensity: 0) == AppleLog.table())
    }
}
