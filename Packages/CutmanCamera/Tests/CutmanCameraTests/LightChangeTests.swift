import Testing

@testable import CutmanCamera

/// Whether the light changed, and by how much.
struct LightChangeTests {
    private func light(_ iso: Double, _ shutter: Double, _ white: SIMD3<Float> = [2, 1, 1.5]) -> SensorLight {
        SensorLight(exposure: iso * shutter, white: white)
    }

    @Test func theRatios() {
        let start = light(400, 1 / 50)
        #expect(LightChange(start: start, now: light(800, 1 / 50)).times == [0.5, 0.5, 0.5])
        #expect(LightChange(start: start, now: light(400, 1 / 100)).times == [2, 2, 2])
        #expect(LightChange(start: start, now: light(400, 1 / 50, [1, 1, 3])).times == [2, 1, 0.5])
    }

    @Test func whatNobodySees() {
        let start = light(400, 1 / 50)
        #expect(LightChange(start: start, now: start).isSame == true)
        #expect(LightChange(start: start, now: light(800, 1 / 100)).isSame == true, "ISO up, shutter down")
        #expect(LightChange(start: start, now: light(402, 1 / 50)).isSame == true)
        #expect(LightChange(start: start, now: light(410, 1 / 50)).isSame == false)
        #expect(LightChange(start: start, now: light(400, 1 / 50, [2, 1, 1.6])).isSame == false)
        #expect(!light(400, 1 / 50).isFar(from: light(408, 1 / 50)))
        #expect(light(400, 1 / 50).isFar(from: light(420, 1 / 50)) && light(420, 1 / 50).isFar(from: light(400, 1 / 50)))
    }

    @Test func aValueThatIsNotOne() {
        let start = light(400, 1 / 50)
        for bad in [
            light(0, 1 / 50), light(.nan, 1), light(.infinity, 1), light(400, 1 / 50, [0, 1, 1]),
            light(400, 1 / 50, [1, .nan, 1]),
        ] {
            #expect(LightChange(start: start, now: bad).isSame == nil)
            #expect(LightChange(start: bad, now: start).isSame == nil)
        }
    }
}
