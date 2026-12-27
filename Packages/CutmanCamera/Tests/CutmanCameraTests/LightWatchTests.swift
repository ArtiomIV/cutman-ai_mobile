import Foundation
import Testing

@testable import CutmanCamera

/// Whose light the left half of the PRO comparison is worked out with.
struct LightWatchTests {
    private func camera(_ iso: Double, white: SIMD3<Float> = [2, 1, 1.5]) -> SensorLight {
        SensorLight(exposure: iso / 100, white: white)
    }

    /// The defect of 27/12: the ISO is already 1600, the frames on their way
    /// are still those of 400, and the left went dark before its time.
    @Test func theFramesOnTheirWayKeepTheirLight() {
        var watch = LightWatch()
        #expect(watch.see(exposure: 4, camera: camera(400)).gain(isTenBit: false) == .one)
        for _ in 0..<12 {
            #expect(watch.see(exposure: 4, camera: camera(1600)).gain(isTenBit: false) == .one)
        }
        #expect(watch.see(exposure: 16, camera: camera(1600)).gain(isTenBit: false) == [0.25, 0.25, 0.25])
        #expect(watch.widestGap == 4)
    }

    /// The first frame may arrive when the camera has changed already.
    @Test func itStartsFromTheFirstFrame() {
        var watch = LightWatch()
        #expect(watch.see(exposure: 4, camera: camera(1600)).gain(isTenBit: false) == .one)
        #expect(watch.see(exposure: 8, camera: camera(1600)).gain(isTenBit: false) == [0.5, 0.5, 0.5])
    }

    /// Nothing written on the frames: as before, the camera's own values.
    @Test func withoutTheFramesTheCamera() {
        var watch = LightWatch()
        _ = watch.see(exposure: nil, camera: camera(400))
        #expect(watch.see(exposure: nil, camera: camera(800)).gain(isTenBit: false) == [0.5, 0.5, 0.5])
        // Written from now on: the two do not mix.
        #expect(watch.see(exposure: 4, camera: camera(800)).gain(isTenBit: false) == [0.5, 0.5, 0.5])
        #expect(!watch.readsFrames)
    }

    /// One frame that says nothing: the light of the one before it.
    @Test func aFrameThatSaysNothing() {
        var watch = LightWatch()
        _ = watch.see(exposure: 4, camera: camera(400))
        _ = watch.see(exposure: 8, camera: camera(800))
        #expect(watch.see(exposure: nil, camera: camera(3200)).gain(isTenBit: false) == [0.5, 0.5, 0.5])
    }

    /// The white is not on the frame.
    @Test func theWhiteIsTheCameras() {
        var watch = LightWatch()
        _ = watch.see(exposure: 4, camera: camera(400))
        let change = watch.see(exposure: 4, camera: camera(400, white: [1, 1, 3]))
        #expect(change.gain(isTenBit: false) == [2, 1, 0.5])
    }

    @Test func whatIsWrittenOnAFrame() {
        let exif: [String: Any] = ["ExposureTime": 0.02, "ISOSpeedRatings": [400]]
        #expect(abs((LightWatch.exposure(exif: exif) ?? 0) - 8) < 1e-9)
        #expect(LightWatch.exposure(exif: nil) == nil)
        #expect(LightWatch.exposure(exif: ["ExposureTime": 0.02]) == nil)
        #expect(LightWatch.exposure(exif: ["ExposureTime": 0.0, "ISOSpeedRatings": [400]]) == nil)
        #expect(LightWatch.exposure(exif: ["ExposureTime": 0.02, "ISOSpeedRatings": [Int]()]) == nil)
        #expect(LightWatch.exposure(exif: ["ExposureTime": Double.nan, "ISOSpeedRatings": [400]]) == nil)
    }

    @Test func theLineOfTheDiary() {
        var watch = LightWatch()
        _ = watch.see(exposure: 4, camera: camera(800))
        #expect(
            watch.report([1: [0.4, 0.2], 0: [0.4, 0.41], -2: [0.42, 0.8]])
                == "compare: light of the frames, gap 2.0x, left/right by stops -2: 42/80 0: 40/41 1: 40/20")
    }
}
