import Testing

@testable import CutmanCamera

private func format(_ resolution: VideoResolution, _ rates: ClosedRange<Double>) -> FormatCapability {
    FormatCapability(
        resolution: resolution, frameRates: [rates], iso: 50...3200, exposure: 0.00001...1,
        stabilization: [.off, .standard])
}

private let phone = CameraCapabilities(lenses: [
    LensCapability(id: "tele", zoom: 5, formats: [format(.uhd4K, 1...60), format(.hd1080, 1...60)]),
    LensCapability(id: "wide", zoom: 1, formats: [format(.uhd4K, 1...30), format(.uhd4K, 1...120)]),
    LensCapability(id: "old", zoom: 0.5, formats: [format(.hd1080, 1...30.00003)]),
])

struct CapabilitiesTests {
    @Test func lensesGoByZoom() {
        #expect(phone.lenses.map(\.id) == ["old", "wide", "tele"])
    }

    @Test func theLensDecidesTheRates() {
        #expect(phone.frameRates(lens: "wide", resolution: .uhd4K) == [25, 30, 50, 60, 120])
        #expect(phone.frameRates(lens: "tele", resolution: .uhd4K) == [25, 30, 50, 60])
        #expect(phone.frameRates(lens: "old", resolution: .hd1080) == [25, 30])
        #expect(phone.frameRates(lens: "old", resolution: .uhd4K).isEmpty)
        #expect(phone.frameRates(lens: "gone", resolution: .uhd4K).isEmpty)
    }

    @Test func tooFastForTheLensDropsAndComesBack() {
        let wanted = 120
        #expect(phone.resolve(wanted: wanted, lens: "wide", resolution: .uhd4K) == .init(fps: 120, limit: nil))
        #expect(phone.resolve(wanted: wanted, lens: "tele", resolution: .uhd4K) == .init(fps: 60, limit: .lens))
        #expect(phone.resolve(wanted: wanted, lens: "wide", resolution: .uhd4K) == .init(fps: 120, limit: nil))
        #expect(phone.resolve(wanted: wanted, lens: "old", resolution: .uhd4K) == nil)
    }

    @Test func aLUTMayLowerTheRateFurther() {
        #expect(
            phone.resolve(wanted: 120, lens: "wide", resolution: .uhd4K, lutLimit: 60) == .init(fps: 60, limit: .lut))
        #expect(
            phone.resolve(wanted: 120, lens: "tele", resolution: .uhd4K, lutLimit: 60) == .init(fps: 60, limit: .lens))
        #expect(phone.resolve(wanted: 30, lens: "wide", resolution: .uhd4K, lutLimit: 60) == .init(fps: 30, limit: nil))
    }

    @Test func whileRecordingOnlyTheLensesWithThatRate() {
        #expect(!phone.canSwitch(to: "tele", whileRecordingAt: 120, resolution: .uhd4K))
        #expect(phone.canSwitch(to: "tele", whileRecordingAt: 60, resolution: .uhd4K))
        #expect(!phone.canSwitch(to: "old", whileRecordingAt: 30, resolution: .uhd4K))
    }

    @Test func antiflickerShutters() {
        #expect(Antiflicker50Hz.shutters(fps: 25) == [0.02, 0.01])
        #expect(Antiflicker50Hz.shutters(fps: 50) == [0.02, 0.01])
        #expect(Antiflicker50Hz.shutters(fps: 60) == [0.01])
        #expect(Antiflicker50Hz.shutters(fps: 120).isEmpty)
    }

    @Test func noStabilizationAbove60() {
        let format = FormatCapability(
            resolution: .hd1080, frameRates: [1...120], iso: 50...3200, exposure: 0.0001...1,
            stabilization: [.off, .standard, .cinematic])
        var settings = CameraSettings()
        settings.stabilization = .cinematic
        #expect(settings.fitted(to: format, fps: 60).stabilization == .cinematic)
        #expect(settings.fitted(to: format, fps: 120).stabilization == .off)
    }

    @Test func valuesOutsideTheLimitsAreFittedNotStored() {
        var settings = CameraSettings()
        settings.iso = .fixed(9000)
        settings.shutter = .fixed(0.5)
        settings.stabilization = .cinematic
        let fitted = settings.fitted(to: format(.uhd4K, 1...60), fps: 50)
        #expect(fitted.iso == .fixed(3200))
        #expect(fitted.shutter == .fixed(0.02))
        #expect(fitted.stabilization == .standard)
        #expect(settings.iso == .fixed(9000))
    }
}
