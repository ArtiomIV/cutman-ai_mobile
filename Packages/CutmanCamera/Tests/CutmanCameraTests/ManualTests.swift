import Foundation
import Testing

@testable import CutmanCamera

struct ManualLimitsTests {
    private let format = FormatCapability(
        resolution: .uhd4K, frameRates: [1...120], iso: 34...3072, exposure: 0.00002...1, stabilization: [.off])

    private func limits(fps: Int, _ edit: (inout CameraSettings) -> Void = { _ in }) -> ManualLimits {
        var settings = CameraSettings()
        edit(&settings)
        return ManualLimits(settings: settings, format: format, fps: fps)
    }

    @Test func isoIsLogarithmicAndRound() {
        let scale = limits(fps: 30).iso
        #expect(scale.value(at: 0) == 34 && scale.value(at: 1) == 3072 && scale.value(at: 7) == 3072)
        #expect(abs(scale.position(of: 34)) < 1e-9 && abs(scale.position(of: 3072) - 1) < 1e-6)
        let doubling = scale.position(of: 400) - scale.position(of: 200)
        #expect(abs(scale.position(of: 1600) - scale.position(of: 800) - doubling) < 1e-6)
        for iso: Float in [50, 100, 640, 1250, 1600] { #expect(scale.value(at: scale.position(of: iso)) == iso) }
        var last: Float = 0
        for step in 0...500 {
            let value = scale.value(at: Double(step) / 500)
            #expect(value >= last && scale.range.contains(value))
            last = value
        }
    }

    @Test(arguments: [(25, 25), (30, 30), (50, 50), (60, 60), (120, 125)])
    func neverLongerThanTheFrame(fps: Int, longest: Int) {
        let scale = limits(fps: fps) { $0.antiflicker = false }.shutter
        #expect(scale.stops.first == 1 / Double(longest))
        #expect(scale.stops.last == 1.0 / 8000)
        #expect(scale.position(of: scale.stops[0]) == 0 && scale.position(of: 1.0 / 8000) == 1)
        for stop in scale.stops { #expect(scale.value(at: scale.position(of: stop)) == stop) }
        #expect(scale.value(at: -1) == scale.stops[0], "right = darker, left = longer")
    }

    @Test func aSlowSensorHasStillOneShutter() {
        #expect(ShutterScale(range: 0.02...1, fps: 120).stops.count == 1)
        #expect(ShutterScale(range: 0.02...1, fps: 120).value(at: 0.7) == 0.02)
    }

    @Test func antiflicker() {
        #expect(limits(fps: 30).shutter.stops == [0.02, 0.01])
        #expect(limits(fps: 30).antiflicker == .limits([0.02, 0.01]))
        #expect(limits(fps: 60).shutter.stops == [0.01])
        #expect(limits(fps: 60).shutter.value(at: 0.9) == 0.01)
        #expect(limits(fps: 60).antiflicker.text == "Antisfarfallio: con questi FPS solo tempo 1/100.")
        #expect(limits(fps: 120).antiflicker == .tooFast(fps: 120))
        #expect(limits(fps: 120).shutter.stops.count > 1, "free again")
        #expect(limits(fps: 30) { $0.iso = .fixed(400) }.antiflicker == .notWithFixedISO)
        #expect(limits(fps: 30) { $0.iso = .fixed(400); $0.shutter = .fixed(0.01) }.antiflicker == .limits([0.02, 0.01]))
        #expect(limits(fps: 30) { $0.antiflicker = false }.antiflicker.text == nil)
    }

    @Test func fittedIsAlwaysANumber() {
        for bad in [Double.nan, .infinity, -.infinity] {
            var settings = CameraSettings()
            settings.iso = .fixed(Float(bad))
            settings.shutter = .fixed(bad)
            settings.focus = .fixed(Float(bad))
            settings.whiteBalance = .fixed(WhiteBalance(kelvin: bad))
            settings.lutIntensity = Float(bad)
            #expect(settings.fitted(to: format, fps: 30) == CameraSettings().fitted(to: format, fps: 30))
            settings.whiteBalance = .fixed(WhiteBalance(kelvin: 5000, tint: bad))
            #expect(settings.fitted(to: format, fps: 30).whiteBalance == .auto)
        }
        #expect(Double.nan.clamped(to: 1...2) == 1)
    }

    @Test func aFixedShutterObeysTheAntiflicker() {
        var settings = CameraSettings()
        settings.shutter = .fixed(1.0 / 250)
        #expect(settings.fitted(to: format, fps: 30).shutter == .fixed(0.01))
        settings.shutter = .fixed(1.0 / 25)
        #expect(settings.fitted(to: format, fps: 30).shutter == .fixed(0.02))
        #expect(settings.fitted(to: format, fps: 60).shutter == .fixed(0.01))
        #expect(settings.fitted(to: format, fps: 120).shutter == .fixed(1.0 / 120), "none without bands: the frame")
        settings.antiflicker = false
        settings.shutter = .fixed(1.0 / 250)
        #expect(settings.fitted(to: format, fps: 30).shutter == .fixed(1.0 / 250))
    }
}

/// What `CaptureEngine.focus` does to the device; the device itself is only on
/// the iPhone.
struct TapPlanTests {
    @Test(arguments: [true, false], [true, false]) func aFixedFocusIsNeverTouched(hasServo: Bool, locked: Bool) {
        #expect(TapPlan(isFocusFixed: true, hasServo: hasServo, locked: locked).focus == .stays)
        #expect(TapPlan(isFocusFixed: false, hasServo: hasServo, locked: locked).focus == (locked ? .once : .follows))
    }

    @Test(arguments: [true, false], [true, false]) func aFixedExposureIsNeverUndone(isFocusFixed: Bool, locked: Bool) {
        #expect(TapPlan(isFocusFixed: isFocusFixed, hasServo: true, locked: locked).exposure == .servo(holds: locked))
        #expect(
            TapPlan(isFocusFixed: isFocusFixed, hasServo: false, locked: locked).exposure == (locked ? .once : .follows))
    }

    /// Whatever is fixed there is a servo: the one that `hasServo` is about.
    @Test func fixedValuesHaveAServo() {
        let format = CameraCapabilities.twoLenses.lenses[0].formats[0]
        for (iso, shutter) in [(true, false), (false, true), (true, true)] {
            var settings = CameraSettings()
            settings.antiflicker = false
            if iso { settings.iso = .fixed(400) }
            if shutter { settings.shutter = .fixed(0.01) }
            #expect(ExposureServo(settings: settings, format: format, fps: 30) != nil)
        }
    }
}

@MainActor
struct ManualControllerTests {
    private let outside = Outside()
    private let driver = FakeDriver(.twoLenses)
    private let reading = CameraReadout(
        iso: 643, shutter: 1.0 / 97, lensPosition: 0.42, white: WhiteBalance(kelvin: 5233, tint: 3.4))

    private func opened() async throws -> CameraController {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctl-\(UUID().uuidString)")
        let camera = CameraController(
            driver: driver, store: try RecordingStore(root: root), environment: outside.environment)
        await camera.open(camera: true, microphone: true)
        return camera
    }

    @Test func aSliderNeverTouchesTheSession() async throws {
        let camera = try await opened()
        await camera.record(rotation: 90)
        for iso in 1...20 { await camera.change { $0.iso = .fixed(Float(iso * 100)) } }
        await camera.change { $0.lutIntensity = 0.5 }
        #expect(driver.calls.filter { $0 == "wide 30" }.count == 1)
        #expect(driver.calls.filter { $0 == "apply" }.count == 21)
        await camera.stop()
        await camera.change { $0.wantedFPS = 60 }
        await camera.change { $0.stabilization = .off }
        #expect(driver.calls.filter { $0 == "wide 60" }.count == 2)
    }

    @Test func aCameraThatOnlyConfigures() async throws {
        let camera = try await opened()
        driver.applies = false
        #expect(await camera.change { $0.iso = .fixed(400) })
        #expect(driver.calls.last == "wide 30")
    }

    /// Reopened: the engine may have been given to somebody else.
    @Test func openingAlwaysConfigures() async throws {
        let camera = try await opened()
        await camera.close()
        await camera.open(camera: true, microphone: true)
        #expect(driver.calls.filter { $0 == "wide 30" }.count == 2)
    }

    @Test func zoomAndLockSayWhatTheCameraHas() async throws {
        let camera = try await opened()
        await camera.setZoom(3)
        await camera.focus(at: SIMD2(0.5, 0.5), locked: true)
        await camera.change { $0.iso = .fixed(800) }
        #expect(camera.zoom == 3 && camera.isFocusLocked)
        await camera.change { $0.wantedFPS = 60 }
        #expect(camera.zoom == 3, "given back after a new format")
        #expect(!camera.isFocusLocked, "a new format starts from automatic")
        await camera.select(lens: "tele")
        #expect(camera.zoom == 1)
    }

    @Test func aSensorNotReadyDoesNotGiveAnOldReason() async throws {
        let camera = try await opened()
        await camera.record(rotation: 90)
        #expect(await camera.change { $0.wantedFPS = 60 } == false)
        #expect(camera.refusal != nil)
        #expect(await camera.fix(.iso) == false)
        #expect(camera.refusal == nil, "that was about the format")
    }

    @Test func fixedFromTheValueOfNow() async throws {
        let camera = try await opened()
        #expect(await camera.fix(.iso) == false, "nothing known yet")
        driver.now = reading
        for control in ManualControl.allCases { #expect(await camera.fix(control)) }
        #expect(camera.book.current.iso == .fixed(640))
        #expect(camera.book.current.shutter == .fixed(0.01))
        #expect(camera.book.current.focus == .fixed(0.42))
        #expect(camera.book.current.whiteBalance == .fixed(WhiteBalance(kelvin: 5250, tint: 3)))
        #expect(ManualControl.allCases.map(camera.text) == ["640", "1/100", "42 %", "5250 K, tinta +3"])
        for control in ManualControl.allCases { await camera.release(control) }
        #expect(camera.book.current == CameraSettings())
        #expect(camera.text(.iso) == "Auto")
    }

    @Test func whatIsStoredStaysWhatIsUsedIsSaid() async throws {
        let camera = try await opened()
        await camera.change {
            $0.iso = .fixed(6400)
            $0.shutter = .fixed(0.02)
        }
        #expect(camera.book.current.iso == .fixed(6400))
        #expect(camera.settingsInUse?.iso == .fixed(3200) && camera.isLimited(.iso) && camera.text(.iso) == "3200")
        #expect(!camera.isLimited(.shutter))
        await camera.change { $0.wantedFPS = 60 }
        #expect(camera.isLimited(.shutter) && camera.text(.shutter) == "1/100")
        #expect(camera.manualLimits?.shutter.stops == [0.01])
        await camera.change { $0.wantedFPS = 30 }
        #expect(!camera.isLimited(.shutter) && camera.text(.shutter) == "1/50")
    }

    /// The panel is still open when the app comes back.
    @Test func liveAgainAfterClosing() async throws {
        let camera = try await opened()
        driver.now = reading
        camera.watchValues(true)
        await camera.close()
        await camera.open(camera: true, microphone: true)
        for _ in 0..<100 where camera.live.readout == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(camera.live.readout == reading)
        await camera.close()
        camera.watchValues(false)
        await camera.open(camera: true, microphone: true)
        try await Task.sleep(for: .milliseconds(300))
        #expect(camera.live.readout == nil, "closed meanwhile: nothing comes back")
    }

    /// One bad number must not stop everything from being remembered.
    @Test func aValueThatIsNotANumber() async throws {
        let camera = try await opened()
        await camera.change {
            $0.iso = .fixed(.nan)
            $0.shutter = .fixed(.infinity)
            $0.focus = .fixed(-.infinity)
            $0.whiteBalance = .fixed(WhiteBalance(kelvin: 5000, tint: .nan))
            $0.lutIntensity = .nan
        }
        #expect(camera.book.current == CameraSettings())
        try await camera.use {
            $0.current.iso = .fixed(.nan)
            try $0.create(named: "Ring")
        }
        await camera.change { $0.wantedFPS = 60 }
        let data = try #require(outside.saved)
        let saved = try #require(CameraMemory.read(data).memory)
        #expect(saved.book.current.wantedFPS == 60 && saved.book.presets.map(\.name) == ["Ring"])
        let zoom = camera.zoom
        await camera.setZoom(.nan)
        #expect(camera.zoom == zoom)
    }

    @Test func aWhiteTheCameraCannotDo() async throws {
        let camera = try await opened()
        await camera.change { $0.whiteBalance = .fixed(WhiteBalance(kelvin: 90_000, tint: -400)) }
        #expect(camera.settingsInUse?.whiteBalance == .fixed(WhiteBalance(kelvin: 8000, tint: -50)))
        #expect(camera.isLimited(.whiteBalance))
        #expect(camera.book.current.whiteBalance == .fixed(WhiteBalance(kelvin: 90_000, tint: -400)))
    }

    @Test func liveOnlyWhileAsked() async throws {
        let camera = try await opened()
        driver.now = reading
        #expect(camera.live.readout == nil)
        camera.watchValues(true)
        for _ in 0..<100 where camera.live.readout == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(camera.live.text(.iso) == "643" && camera.live.text(.shutter) == "1/97")
        await camera.close()
        #expect(camera.live.readout == nil && camera.live.text(.iso) == "–")
        try await Task.sleep(for: .milliseconds(300))
        #expect(camera.live.readout == nil)
    }
}
