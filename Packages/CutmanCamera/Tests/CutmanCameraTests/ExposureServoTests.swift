import Foundation
import Testing

@testable import CutmanCamera

struct ExposureServoTests {
    private let format = FormatCapability(
        resolution: .uhd4K, frameRates: [1...120], iso: 50...3200, exposure: 0.00002...1, stabilization: [.off])

    private func settings(_ edit: (inout CameraSettings) -> Void) -> CameraSettings {
        var settings = CameraSettings()
        edit(&settings)
        return settings
    }

    /// A scene that wants `light` = ISO x seconds; returns where it settles.
    private func settle(_ servo: ExposureServo, light: Double, steps: Int = 10) -> (iso: Float, shutter: Double, moves: Int) {
        var iso: Float = 100
        var shutter = 0.01
        var late = 0
        for i in 0..<(steps + 10) {
            let offset = Float(log2(Double(iso) * shutter / light))
            if let next = servo.step(iso: iso, shutter: shutter, offset: offset) {
                (iso, shutter) = next
                if i >= steps { late += 1 }
            }
        }
        return (iso, shutter, late)
    }

    @Test func iOSDoesItAloneWhenNothingIsAsked() {
        #expect(ExposureServo(settings: settings { $0.antiflicker = .off }, format: format, fps: 30) == nil)
        // No shutter without bands exists at 120.
        #expect(ExposureServo(settings: CameraSettings(), format: format, fps: 120) == nil)
        #expect(ExposureServo(settings: settings { $0.antiflicker = .hz60 }, format: format, fps: 120)?.steps == [1.0 / 120])
    }

    @Test(arguments: [0.5, 2.0, 8.0, 40.0]) func withoutBands(light: Double) throws {
        let servo = try #require(ExposureServo(settings: CameraSettings(), format: format, fps: 30))
        let end = settle(servo, light: light)
        #expect(end.moves == 0, "it must stop, not pump")
        #expect(abs(log2(Double(end.iso) * end.shutter / light)) < 0.1)
        #expect(light < 0.5 || [0.02, 0.01].contains(end.shutter))
    }

    @Test(arguments: [30, 60, 120], [0.5, 2.0, 8.0, 40.0]) func withoutBandsAt60Hz(fps: Int, light: Double) throws {
        let servo = try #require(ExposureServo(settings: settings { $0.antiflicker = .hz60 }, format: format, fps: fps))
        let end = settle(servo, light: light)
        #expect(end.moves == 0, "it must stop, not pump")
        #expect([1.0 / 60, 1.0 / 120].contains(end.shutter) && end.shutter <= 1 / Double(fps))
        // The ISO makes up for the shutter, as far as it goes.
        #expect(abs(log2(Double(end.iso) / (light / end.shutter).clamped(to: 50...3200))) < 0.1)
    }

    /// A shutter by hand stays where it is, bands or not; the ISO follows.
    @Test(arguments: Antiflicker.allCases, [25, 60, 250, 1000]) func byHandNothingSnaps(lights: Antiflicker, by: Int) throws {
        let wanted = 1 / Double(by)
        let servo = try #require(
            ExposureServo(
                settings: settings { $0.antiflicker = lights; $0.shutter = .fixed(wanted) }, format: format, fps: 25))
        let end = settle(servo, light: 2)
        #expect(end.shutter == wanted && end.moves == 0)
        #expect(abs(log2(Double(end.iso) * wanted / 2)) < 0.1)
    }

    @Test func fixedISOFreeShutterAndTheReverse() throws {
        let byShutter = try #require(
            ExposureServo(settings: settings { $0.iso = .fixed(800) }, format: format, fps: 30))
        let a = settle(byShutter, light: 4)
        #expect(a.iso == 800 && abs(a.shutter - 0.005) < 0.0005 && a.moves == 0)
        let byISO = try #require(
            ExposureServo(settings: settings { $0.shutter = .fixed(0.01) }, format: format, fps: 30))
        let b = settle(byISO, light: 4)
        #expect(b.shutter == 0.01 && abs(b.iso - 400) < 40 && b.moves == 0)
    }

    @Test func neverPastTheLimits() throws {
        let servo = try #require(ExposureServo(settings: CameraSettings(), format: format, fps: 50))
        let dark = settle(servo, light: 5000)
        #expect(dark.iso == 3200 && dark.shutter == 0.02 && dark.moves == 0)
        let bright = settle(servo, light: 0.0001)
        #expect(bright.iso == 50 && bright.shutter >= 0.00002)
    }
}
