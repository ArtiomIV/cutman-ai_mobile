import CutmanCamera
import Foundation
import Testing

@testable import CutmanMobile

/// What the tiles and the pages of «Impostazioni» say.
@MainActor
@Suite("Settings pages", .serialized)
struct SettingsPageTests {
    private typealias Looks = CameraLooksTests

    @Test("every tile says the value in use")
    func tiles() async throws {
        let rig = try await Looks.opened()
        func value(_ page: SettingsPage) -> String { page.value(rig.host) }
        #expect(SettingsPage.tiles.map(value) == [
            "4K 30 · Standard", "Standard", "ISO auto · 50 Hz", "Nessuno", "Nessuno", "In galleria",
        ])
        await rig.host.choose(lut: BuiltInLUT.contrast.rawValue)
        #expect(await rig.host.createPreset(named: "Interno") == nil)
        await rig.host.change {
            $0.iso = .fixed(640)
            $0.antiflicker = .off
            $0.resolution = .hd1080
            $0.wantedFPS = 120
        }
        #expect(value(.format) == "1080p 120 · Standard")
        #expect(value(.stabilization) == "Spenta", "above 60 there is none, whatever was chosen")
        #expect(value(.light) == "ISO 640" && value(.lut) == "Contrasto")
        await rig.host.change { $0.antiflicker = .hz60 }
        #expect(value(.light) == "ISO 640 · 60 Hz")
        #expect(value(.preset) == "Interno · modificato")
        rig.host.save(to: .noCopy)
        #expect(value(.file) == "Solo regia")
        await rig.model.setUsesRegia(false)
        #expect(value(.file) == "In galleria", "without the regia it is the only place")
    }

    @Test("a rate this lens does not have: struck out, and why")
    func missingRates() async throws {
        let rig = try await Looks.opened()
        #expect(CameraWords.missingRates(rig.controller) == nil)
        await rig.host.select(lens: "tele")
        #expect(CameraWords.missingRates(rig.controller) == "Con 5x in 4K non c'è 120.")
    }

    @Test("why the stabilization is not the chosen one")
    func stabilization() async throws {
        let rig = try await Looks.opened()
        let usual = StabilizationChoice(rig.controller)
        #expect(usual.used == .standard && usual.reason == nil && usual.modes == StabilizationMode.allCases)
        await rig.host.change { $0.wantedFPS = 120 }
        let fast = StabilizationChoice(rig.controller)
        #expect(fast.used == .off && fast.reason?.contains("120 fps") == true)
    }

    @Test("the line under «Antisfarfallio», for each choice only the shutters «Auto» has now")
    func lights() {
        #expect(LightPage.detail(.off, now: .off) == "Le luci del palazzetto possono lampeggiare nel video.")
        #expect(LightPage.detail(.hz50, now: .automatic([1.0 / 50, 1.0 / 100])) == "Italia ed Europa. Su Auto usa 1/50 e 1/100.")
        #expect(LightPage.detail(.hz50, now: .automatic([1.0 / 100])) == "Italia ed Europa. Su Auto usa 1/100.", "at 60 fps")
        #expect(LightPage.detail(.hz50, now: .tooFast(fps: 120)) == "Italia ed Europa.")
        #expect(LightPage.detail(.hz60, now: .automatic([1.0 / 60, 1.0 / 120])) == "Stati Uniti e altri Paesi a 60 Hz. Su Auto usa 1/60 e 1/120.")
    }

    @Test("a preset in one line: only what is fixed, after the ISO, and the antiflicker")
    func values() {
        var settings = CameraSettings()
        let name: (String?) -> String = { _ in "Contrasto" }
        #expect(CameraWords.values(settings, lutName: name) == "4K 30 · Nessun LUT · Standard · ISO auto · 50 Hz")
        settings.lutID = "x"
        settings.iso = .fixed(640)
        settings.shutter = .fixed(1 / 100)
        settings.whiteBalance = .fixed(WhiteBalance(kelvin: 4500))
        #expect(CameraWords.values(settings, lutName: name) == "4K 30 · Contrasto · Standard · ISO 640 · 1/100 · 50 Hz · 4500K")
        settings.antiflicker = .off
        #expect(CameraWords.values(settings, lutName: name) == "4K 30 · Contrasto · Standard · ISO 640 · 1/100 · 4500K")
        settings.saveFormat = .log
        #expect(CameraWords.values(settings, lutName: name).hasSuffix("4500K · Log"), "«Qualità» is part of a preset")
        settings.saveFormat = .custom
        settings.custom.colour = .hdr
        #expect(CameraWords.values(settings, lutName: name).hasSuffix("4500K · HEVC HDR 60 Mb/s"))
    }
}
