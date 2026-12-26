import CutmanCamera
import Foundation
import Testing

@testable import CutmanMobile

/// «Ripristina» in the pages of the settings (T16.46).
@MainActor
@Suite("Restore", .serialized)
struct RestoreTests {
    private typealias Looks = CameraLooksTests
    private static let start = "4K 30 · Nessun LUT · Standard · ISO auto · 50 Hz"
    private static let inUse = "Sono già i valori in uso."

    @Test("the arrow is on the pages whose values are in the presets")
    func pages() {
        #expect(Set(SettingsPage.allCases.filter { !$0.hasRestore }) == [.file, .driveVideos, .buttons, .phone])
    }

    @Test("without a preset only the values of the app; off when they are those in use")
    func choicesWithoutAPreset() async throws {
        let rig = try await Looks.opened()
        let untouched = RestoreChoice.all(rig.controller)
        #expect(untouched.map(\.id) == [.app] && untouched[0].title == "Valori di partenza dell'app")
        #expect(untouched[0].values == Self.start && untouched[0].reason == Self.inUse)
        await rig.host.change { $0.iso = .fixed(1600) }
        #expect(RestoreChoice.all(rig.controller).map(\.reason) == [nil])
    }

    @Test("with a preset both, each with its values; the preset's is off until something changes")
    func choicesWithAPreset() async throws {
        let rig = try await Looks.opened()
        await rig.host.change { $0.iso = .fixed(640) }
        await rig.host.choose(lut: BuiltInLUT.contrast.rawValue)
        _ = await rig.host.createPreset(named: "Interno")
        let choices = RestoreChoice.all(rig.controller)
        #expect(choices.map(\.title) == ["Valori del preset «Interno»", "Valori di partenza dell'app"])
        #expect(choices.map(\.values) == ["4K 30 · Contrasto · Standard · ISO 640 · 50 Hz", Self.start])
        #expect(choices.map(\.reason) == [Self.inUse, nil])
        await rig.host.change { $0.iso = .fixed(1600) }
        #expect(RestoreChoice.all(rig.controller).map(\.reason) == [nil, nil])
    }

    @Test("both are said, and «Annulla» brings back the values, the preset and its «modificato»", arguments: [PresetBook.Origin.preset, .app])
    func undo(origin: PresetBook.Origin) async throws {
        let rig = try await Looks.opened()
        await rig.host.change { $0.iso = .fixed(640) }
        _ = await rig.host.createPreset(named: "Interno")
        rig.host.slide("iso") { $0.iso = .fixed(1600) }
        rig.host.settingsPage = .light
        rig.model.sheet = .settings
        await rig.host.restore(origin)
        #expect(rig.settings.iso == (origin == .preset ? .fixed(640) : .auto))
        #expect(rig.host.presetSpoken == (origin == .preset ? "Interno" : "Nessuno"))
        #expect(rig.host.undoNotice == CameraNotice(tone: .good, title: "Valori ripristinati", action: .undo))
        #expect(rig.controller.book.presets.map(\.settings.iso) == [.fixed(640)])
        await rig.host.undoPreset()
        #expect(rig.settings.iso == .fixed(1600), "also what the slider was still sending")
        #expect(rig.host.presetSpoken == "Interno, modificato" && rig.host.undoNotice == nil)
    }

    @Test("not the place of the files, nor the aids")
    func whatStays() async throws {
        let rig = try await Looks.opened()
        rig.host.save(to: .noCopy)
        rig.controller.setAids { $0.zebra = true }
        await rig.host.change { $0.saveFormat = .log }
        await rig.host.restore(.app)
        #expect(rig.settings == CameraSettings())
        #expect(rig.controller.storage.target == .noCopy && rig.controller.aids.zebra)
    }

    @Test("recording: what cannot change is off with the reason, and refused; the rest is restored")
    func whileRecording() async throws {
        let rig = try await Looks.opened()
        await rig.host.change { $0.wantedFPS = 60 }
        _ = await rig.host.createPreset(named: "Ingressi")
        await rig.host.change { $0.iso = .fixed(1600) }
        await rig.host.record()
        let choices = RestoreChoice.all(rig.controller)
        #expect(choices[0].reason == nil && choices[1].reason?.contains("Mentre registri") == true)
        await rig.host.restore(.app)
        #expect(rig.host.message?.tone == .bad && rig.host.message?.detail?.contains("FPS") == true)
        #expect(rig.host.presetSpoken == "Ingressi, modificato" && rig.settings.iso == .fixed(1600))
        await rig.host.restore(.preset)
        #expect(rig.settings.iso == .auto && rig.settings.wantedFPS == 60 && rig.host.undoNotice != nil)
        await rig.host.undoPreset()
        #expect(rig.settings.iso == .fixed(1600))
        await rig.host.toggleRecording()
    }
}
