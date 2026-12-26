import CutmanCamera
import SwiftUI
import Testing

@testable import CutmanMobile

/// The sheets and the PRO panel keep their size, whatever they show (T16.41).
@MainActor
@Suite("Sheets", .serialized)
struct SheetTests {
    private typealias Looks = CameraLooksTests
    private static let iPhone17 = (size: CGSize(width: 402, height: 874), insets: EdgeInsets(top: 62, leading: 0, bottom: 34, trailing: 0))

    @Test("on comes from the front, back from behind, also between the pages of «File»")
    func slides() {
        #expect(PageSlide.between(nil, .format) == .forward)
        #expect(PageSlide.between(.format, nil) == .back)
        #expect(PageSlide.between(.file, .saveFormat) == .forward)
        #expect(PageSlide.between(.savePlace, .file) == .back)
        #expect(PageSlide.between(.saveFormat, nil) == .back)
        #expect(PageSlide.between(.format, .light) == .forward, "in the list of a phone lying down")
        #expect(PageSlide.forward.from > 0 && PageSlide.back.from == -PageSlide.forward.from)
    }

    @Test("the camera remembers the way the page of now came")
    func slideOfTheHost() async throws {
        let rig = try await Looks.opened()
        rig.host.settingsPage = .file
        #expect(rig.host.settingsSlide == .forward)
        rig.host.settingsPage = .saveFormat
        rig.host.settingsPage = .file
        #expect(rig.host.settingsSlide == .back)
        rig.host.settingsPage = .file
        #expect(rig.host.settingsSlide == .back, "the same page is not a new one")
    }

    @Test("the tiles fit on an iPhone 17 without scrolling, with one more row too")
    func homeFits() async throws {
        let rig = try await Looks.opened()
        let layout = CameraLayout(size: Self.iPhone17.size, insets: Self.iPhone17.insets, orientation: .portrait)
        let width = layout.sheet().width - 2 * SheetSize.side
        let home = UIHostingController(
            rootView: VStack(spacing: SheetSize.gap) { SettingsHome(host: rig.host, model: rig.model) })
        let height = home.sizeThatFits(in: CGSize(width: width, height: .infinity)).height
        let room = SheetSize.room(layout, insets: Self.iPhone17.insets)
        #expect(height > 400 && height + 52 + SheetSize.gap <= room, "\(height) of \(room)")
    }

    // MARK: - PRO

    @Test("the PRO panel is as tall for each control, warned or not, upright and lying down", arguments: [382.0, 299])
    func panelHeight(width: Double) async throws {
        let rig = try await Looks.opened()
        func heights() -> Set<Double> {
            Set(
                ManualControl.allCases.map { control in
                    rig.host.control = control
                    let panel = UIHostingController(rootView: ProPanel(host: rig.host, controller: rig.controller))
                    let size = panel.sizeThatFits(in: CGSize(width: width, height: .infinity))
                    #expect(size.width <= width, "\(control): \(size.width)")
                    return size.height.rounded()
                })
        }
        let usual = heights()
        #expect(usual.count == 1, "\(usual)")
        await rig.host.change {
            $0.iso = .fixed(1600)
            $0.shutter = .fixed(1 / 500)
            $0.focus = .fixed(0.5)
            $0.whiteBalance = .fixed(WhiteBalance(kelvin: 5600, tint: 12))
        }
        #expect(rig.host.shortLine(for: .shutter).isWarning)
        #expect(heights() == usual)
        await rig.host.change { $0.wantedFPS = 120 }
        #expect(rig.host.shortLine(for: .shutter).isWarning)
        #expect(heights() == usual)
    }

    @Test("the values with one tap: «Auto» apart, only those the camera has, the one in use marked")
    func quickValues() async throws {
        let rig = try await Looks.opened(compareSeconds: 0.05)
        func texts(_ control: ManualControl) -> [String] { rig.host.quickValues(control).map(\.text) }
        func on(_ control: ManualControl) -> [String] { rig.host.quickValues(control).filter(\.isOn).map(\.text) }
        let isos = try #require(rig.host.limits).iso.range
        #expect(!texts(.iso).isEmpty && texts(.iso) == ["100", "400", "800", "1600", "3200"].filter { isos.contains(Float($0)!) })
        #expect(texts(.shutter) == ["1/50", "1/100", "1/250", "1/500", "1/1000"])
        #expect(texts(.focus) == ["Vicino", "Medio", "Lontano"])
        #expect(texts(.whiteBalance) == ["3200", "4000", "4500", "5600", "6500"])
        #expect(ManualControl.allCases.allSatisfy { on($0).isEmpty }, "all on «Auto»")

        for control in ManualControl.allCases {
            let value = try #require(rig.host.quickValues(control).dropFirst().first)
            rig.host.use(value, of: control)
            await rig.host.slid()
            #expect(rig.controller.isFixed(control))
            #expect(on(control) == [value.text], "\(control)")
        }
        #expect(rig.settings.iso == .fixed(400) && rig.settings.focus == .fixed(0.5) && rig.settings.shutter == .fixed(1 / 100))
        await Looks.until("whole by itself") { rig.camera.preview.split == .off }
    }

    @Test("the shutters with one tap follow the lights and the rate; a green dot and a sign on the slider for those without bands")
    func quickShutters() async throws {
        let rig = try await Looks.opened()
        func shown() -> (all: [String], green: [String]) {
            let values = rig.host.quickValues(.shutter)
            #expect(values.allSatisfy { ($0.dot != nil) == $0.spoken.hasSuffix("non lampeggia") })
            return (values.map(\.text), values.filter { $0.dot != nil }.map(\.text))
        }
        #expect(shown() == (["1/50", "1/100", "1/250", "1/500", "1/1000"], ["1/50", "1/100"]))
        await rig.host.change { $0.antiflicker = .hz60 }
        #expect(shown() == (["1/60", "1/120", "1/250", "1/500", "1/1000"], ["1/60", "1/120"]))
        await rig.host.change { $0.antiflicker = .hz50; $0.wantedFPS = 60 }
        #expect(shown() == (["1/100", "1/250", "1/500", "1/1000"], ["1/100"]))
        #expect(rig.host.limits?.safeShutterMarks.count == 1)
        await rig.host.change { $0.antiflicker = .off }
        #expect(shown().green.isEmpty && rig.host.limits?.safeShutterMarks.isEmpty == true)
        // Any of them is used as it is.
        let fast = try #require(rig.host.quickValues(.shutter).last)
        rig.host.use(fast, of: .shutter)
        await rig.host.slid()
        #expect(rig.controller.settingsInUse?.shutter == .fixed(1 / 1000) && !rig.controller.isLimited(.shutter))
    }

    @Test("a sign of the slider is over the middle of the knob, from one end to the other")
    func sliderMarks() {
        let size = CGSize(width: 260, height: 44)
        let places = [0, 0.25, 0.5, 1].map { SliderTrack.middle(of: $0, in: size) }
        #expect(places == places.sorted() && abs(places[2] - size.width / 2) < 1, "\(places)")
        #expect(places[0] >= 0 && places[3] <= size.width && abs(places[0] + places[3] - size.width) < 1, "\(places)")
    }

    @Test("the one line of the panel: short, and nothing lost of what the page says")
    func shortLines() async throws {
        let rig = try await Looks.opened()
        #expect(rig.host.shortLine(for: .iso).text == rig.host.line(for: .iso).text)
        await rig.host.change { $0.iso = .fixed(1600) }
        #expect(rig.host.shortLine(for: .iso).text == "ISO fisso e tempo Auto: le luci possono lampeggiare")
        await rig.host.change { $0.shutter = .fixed(1 / 500) }
        #expect(rig.host.shortLine(for: .shutter).text == "1/500 può lampeggiare con le luci a 50 Hz")
        await rig.host.change { $0.shutter = .fixed(1 / 50); $0.wantedFPS = 60 }
        #expect(rig.host.shortLine(for: .shutter).text == "Si usa 1/60: può lampeggiare con le luci a 50 Hz")
        await rig.host.change { $0.antiflicker = .hz60 }
        #expect(rig.host.shortLine(for: .shutter).text == "Hai scelto 1/50, qui si usa 1/60")
        await rig.host.change { $0.antiflicker = .hz50; $0.shutter = .auto; $0.wantedFPS = 120 }
        #expect(rig.host.shortLine(for: .iso).text == rig.host.line(for: .iso).text)
        #expect(rig.host.shortLine(for: .shutter).text == "A 120 fps le luci possono lampeggiare")
    }
}
