import Foundation
import Testing

@testable import CutmanCamera

struct SettingsTextsTests {
    private func name(_ id: String?) -> String {
        switch id {
        case nil: "Nessuno"
        case "gone": "LUT eliminato"
        case let id?: BuiltInLUT(rawValue: id)?.name ?? "?"
        }
    }

    private func settings(_ edit: (inout CameraSettings) -> Void) -> CameraSettings {
        var settings = CameraSettings()
        edit(&settings)
        return settings
    }

    @Test func summaries() {
        let indoor = settings {
            $0.iso = .fixed(640)
            $0.lutID = BuiltInLUT.contrast.rawValue
        }
        #expect(indoor.summary(lutName: name) == "4K/30 · ISO 640 · Contrasto")
        let talk = settings {
            $0.resolution = .hd1080
            $0.wantedFPS = 25
            $0.lutID = "gone"
        }
        #expect(talk.summary(lutName: name) == "1080p/25 · ISO Auto · LUT eliminato")
        #expect(talk.longSummary(lutName: name) == "1080p · 25 fps · ISO Auto · 50 Hz · LUT eliminato")
        #expect(CameraSettings().summary(lutName: name) == "4K/30 · ISO Auto · Nessun LUT")
        let new = settings {
            $0.iso = .fixed(1600)
            $0.shutter = .fixed(0.01)
            $0.lutID = BuiltInLUT.contrast.rawValue
        }
        #expect(new.longSummary(lutName: name) == "4K · 30 fps · ISO 1600 · tempo 1/100 · 50 Hz · LUT Contrasto")
        let abroad = settings { $0.antiflicker = .hz60 }
        #expect(abroad.longSummary(lutName: name) == "4K · 30 fps · ISO Auto · 60 Hz · Nessun LUT")
        #expect(!settings { $0.antiflicker = .off }.longSummary(lutName: name).contains("Hz"))
        #expect(settings { $0.shape = .fourFive }.longSummary(lutName: name) == "4K · 30 fps · 4:5 · ISO Auto · 50 Hz · Nessun LUT")
        #expect(
            abroad.differences(from: CameraSettings(), lutName: name).map(\.text)
                == ["Antisfarfallio: 50 Hz nel preset, 60 Hz adesso"])
    }

    @Test func theDifferenceOfTheSketch() throws {
        var book = PresetBook()
        #expect(book.differences(lutName: name).isEmpty)
        book.current.iso = .fixed(640)
        try book.create(named: "Interno")
        #expect(book.differences(lutName: name).isEmpty)
        book.current.iso = .fixed(1600)
        #expect(book.differences(lutName: name).map(\.text) == ["ISO: 640 nel preset, 1600 adesso"])
    }

    /// The asterisk and the list never disagree: a new setting must be in both.
    /// `Int` closes the app for these.
    @Test(arguments: [Double.nan, .infinity, 1e300]) func whatIsNotANumberHasNoText(bad: Double) {
        #expect(CameraSettings.text(iso: .fixed(Float(bad))) == "–")
        #expect(CameraSettings.text(shutter: bad).contains("–"))
        #expect(CameraSettings.text(lens: Float(bad)) == "– %")
        #expect(CameraSettings.text(white: WhiteBalance(kelvin: bad, tint: bad)).hasPrefix("– K"))
    }

    @Test func everySettingHasItsLine() throws {
        let other = settings {
            $0.resolution = .hd1080
            $0.wantedFPS = 60
            $0.shape = .square
            $0.stabilization = .cinematicExtended
            $0.antiflicker = .off
            $0.iso = .fixed(400)
            $0.shutter = .fixed(1.0 / 250)
            $0.focus = .fixed(0.45)
            $0.whiteBalance = .fixed(WhiteBalance(kelvin: 5600, tint: -10))
            $0.lutID = BuiltInLUT.warm.rawValue
            $0.lutIntensity = 0.8
            $0.lutInVideo = false
            $0.saveFormat = .custom
            $0.custom.codec = .h264
        }
        let found = other.differences(from: CameraSettings(), lutName: name)
        #expect(Set(found.map(\.setting)) == Set(SettingDifference.Setting.allCases))
        #expect(Set(found.map(\.text)).count == found.count)
        let raw = try JSONSerialization.jsonObject(with: JSONEncoder().encode(other)) as? [String: Any]
        #expect(raw?.count == found.count, "a setting without its line")
        #expect(found.last { $0.setting == .shape }?.text == "Proporzioni: Auto nel preset, 1:1 adesso")
        #expect(found.last { $0.setting == .shutter }?.text == "Tempo: Auto nel preset, 1/250 adesso")
        #expect(found.last { $0.setting == .antiflicker }?.text == "Antisfarfallio: 50 Hz nel preset, spento adesso")
        #expect(found.last { $0.setting == .whiteBalance }?.text == "Kelvin: Auto nel preset, 5600 K, tinta -10 adesso")
        #expect(found.last { $0.setting == .lutIntensity }?.text == "Intensità del LUT: 100 % nel preset, 80 % adesso")
    }
}

@MainActor
struct PresetControllerTests {
    private let outside = Outside()
    private let driver = FakeDriver(.twoLenses)

    private func opened() async throws -> CameraController {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctl-\(UUID().uuidString)")
        let camera = CameraController(
            driver: driver, store: try RecordingStore(root: root), environment: outside.environment)
        await camera.open(camera: true, microphone: true)
        return camera
    }

    @Test func aPresetWhileRecording() async throws {
        let camera = try await opened()
        try await camera.use { try $0.create(named: "Interno") }
        let indoor = try #require(camera.book.activeID)
        await camera.change { $0.wantedFPS = 60 }
        try await camera.use { try $0.create(named: "Ingressi") }
        await camera.change { $0.iso = .fixed(1250) }
        try await camera.use { try $0.create(named: "Buio") }
        let dark = try #require(camera.book.activeID)
        let fast = try #require(camera.book.presets.first { $0.name == "Ingressi" }?.id)
        await camera.record(rotation: 90)

        let refused = try await camera.selectPreset(indoor)
        #expect(!refused.isApplied && refused.undo == nil)
        #expect(camera.refusal == .whileRecording([.frameRate]))
        #expect(camera.refusal?.text.contains("FPS") == true)
        #expect(camera.book.activeID == dark && camera.book.current.wantedFPS == 60)
        // The same size and rate: at once.
        #expect(try await camera.selectPreset(fast).isApplied)
        #expect(camera.refusal == nil && camera.book.current.iso == .auto)
        await camera.stop()
        #expect(try await camera.selectPreset(indoor).isApplied)
        #expect(camera.active?.fps == 30)
        await #expect(throws: PresetError.notFound) { try await camera.selectPreset(UUID()) }
    }

    @Test func restoringWhileRecording() async throws {
        let camera = try await opened()
        await camera.change { $0.wantedFPS = 60 }
        try await camera.use { try $0.create(named: "Ingressi") }
        await camera.change { $0.iso = .fixed(1250) }
        await camera.record(rotation: 90)
        let before = camera.book
        let refused = try await camera.restore(.app)
        #expect(!refused.isApplied && refused.undo == nil && camera.refusal == .whileRecording([.frameRate]))
        #expect(camera.book == before, "not the ISO either")
        // The same size and rate: at once.
        let undo = try #require(try await camera.restore(.preset).undo)
        #expect(camera.refusal == nil && camera.book.current.iso == .auto && camera.active?.fps == 60)
        #expect(await camera.undoPreset(undo))
        #expect(camera.book == before)
        await camera.stop()
        #expect(try await camera.restore(.app).isApplied)
        #expect(camera.active?.fps == 30 && camera.book.current == CameraSettings() && camera.book.active == nil)
        await #expect(throws: PresetError.notFound) { try await camera.restore(.preset) }
    }

    @Test func aRestoreTheCameraRefuses() async throws {
        let camera = try await opened()
        await camera.change { $0.wantedFPS = 60 }
        await camera.change { $0.iso = .fixed(1250) }
        let before = camera.book
        driver.failing = (1, 0)
        let refused = try await camera.restore(.app)
        #expect(!refused.isApplied && refused.undo == nil && camera.refusal == .cameraFailed)
        #expect(camera.book == before && camera.active?.fps == 60 && camera.state == .ready)
        // What is on disk is what is in use.
        let saved = CameraMemory.read(try #require(outside.saved)).memory
        #expect(saved?.book == before)
    }

    @Test func undo() async throws {
        let camera = try await opened()
        try await camera.use { try $0.create(named: "Interno") }
        let indoor = try #require(camera.book.activeID)
        await camera.change { $0.iso = .fixed(1250) }
        try await camera.use { try $0.create(named: "Ingressi") }
        await camera.change { $0.wantedFPS = 60 }
        let undo = try #require(try await camera.selectPreset(indoor).undo)
        #expect(camera.active?.fps == 30)
        #expect(await camera.undoPreset(undo))
        #expect(camera.active?.fps == 60 && camera.book.isModified && camera.book.active?.name == "Ingressi")
    }
}
