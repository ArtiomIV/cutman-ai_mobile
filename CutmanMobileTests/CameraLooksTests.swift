import CutmanAppModel
import CutmanCamera
import Foundation
import SwiftUI
import Testing
import UIKit
import UniformTypeIdentifiers

@testable import CutmanMobile

/// The panels and the pages of the camera (T16.19-T16.26), over the false
/// camera and a real library on disk.
@MainActor
@Suite("Camera looks", .serialized)
struct CameraLooksTests {
    @MainActor
    struct Rig {
        let host: CameraHost
        let model: AppModel
        let camera: FixtureCamera
        let folder: URL
        var controller: CameraController { host.controller! }
        var settings: CameraSettings { controller.book.current }
    }

    static func opened(
        messageSeconds: Double = 60, undoSeconds: Double = 60, compareSeconds: Double = 2,
        spoil: (LUTLibrary, URL) throws -> Void = { _, _ in },
        freeSpace: @escaping @Sendable () -> Int64? = { 200_000_000_000 }
    ) async throws -> Rig {
        let model = Fixture.cameraReady.makeModel()
        let camera = FixtureCamera(now: { Date() })
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("looks-\(UUID().uuidString)")
        let root = folder.appendingPathComponent("LUT")
        try spoil(try LUTLibrary(root: root), folder)
        let library = try LUTLibrary(root: root)
        let host = CameraHost(
            model: model,
            parts: CameraParts(
                makeDriver: { camera }, makeLibrary: { library }, store: try RecordingStore(root: folder),
                saveCopy: { _ in true }, permissions: CameraPermissions(answer: { _ in .granted }, ask: { _ in }),
                memory: InMemoryKeyValueStore(), freeSpace: freeSpace,
                battery: { BatteryReading(percent: 80, isCharging: false) }, messageSeconds: messageSeconds,
                undoSeconds: undoSeconds, compareSeconds: compareSeconds))
        host.scene(isActive: true, isBackground: false)
        await host.settled()
        #expect(host.controller?.state == .ready)
        return Rig(host: host, model: model, camera: camera, folder: folder)
    }

    static func until(_ what: Comment, _ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(25)) }
        #expect(condition(), what)
    }

    private func file(_ name: String, _ data: Data, in rig: Rig) throws -> URL {
        try file(name, data, in: rig.folder)
    }

    private func file(_ name: String, _ data: Data, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private var cube: Data {
        var recipe = LUTRecipe()
        recipe.contrast = 20
        return recipe.table().cubeFile(title: "x")
    }

    // MARK: - LUT

    @Test("one panel at a time; closing the LUT panel makes the picture whole")
    func panels() async throws {
        let rig = try await Self.opened()
        rig.host.panel = .lut
        rig.host.toggleCompare()
        #expect(!rig.host.isComparing, "«Nessuno» has nothing to compare")
        #expect(rig.host.message?.detail == "Scegli un LUT per confrontarlo.")
        await rig.host.choose(lut: BuiltInLUT.warm.rawValue)
        #expect(rig.host.lutInUse == "Caldo")
        rig.host.toggleCompare()
        #expect(rig.host.isComparing && rig.camera.preview.split == .lut)
        await rig.host.choose(lut: nil)
        #expect(!rig.host.isComparing && rig.host.lutInUse == nil)
        await rig.host.choose(lut: BuiltInLUT.cold.rawValue)
        rig.host.toggleCompare()
        rig.host.isFormatOpen = true
        #expect(rig.host.panel == .format && !rig.host.isComparing && rig.camera.preview.split == .off)
    }

    @Test("a slider sends many values: the last one of each is in the camera")
    func slides() async throws {
        let rig = try await Self.opened()
        await rig.host.choose(lut: BuiltInLUT.warm.rawValue)
        for percent in stride(from: 100, through: 40, by: -1) {
            rig.host.slide("intensity") { $0.lutIntensity = Float(percent) / 100 }
        }
        rig.host.slide("other") { $0.lutInVideo = false }
        await rig.host.slid()
        #expect(rig.settings.lutIntensity == 0.4 && !rig.settings.lutInVideo)
        #expect(rig.camera.look.intensity == 0.4)
    }

    @Test("import: read, shown before and after, saved with a name, in use")
    func importing() async throws {
        let rig = try await Self.opened()
        rig.host.panel = .lut
        rig.host.importLUT(try file("arena_33.CUBE", cube, in: rig))
        guard case .reading(let reading) = rig.host.card else { throw TestFailure() }
        #expect(reading.name == "arena_33.CUBE" && rig.host.panel == nil)
        await Self.until("read") { if case .importing = rig.host.card { true } else { false } }
        guard case .importing(let draft) = rig.host.card else { throw TestFailure() }
        #expect(draft.name == "arena_33")
        guard case .candidate = rig.camera.preview.split else { throw TestFailure() }
        #expect(rig.settings.lutID == nil, "nothing changed yet")

        draft.name = "Caldo"
        await rig.host.saveImport()
        #expect(draft.problem == "C'è già un LUT «Caldo». Scegli un altro nome.")
        #expect(rig.host.card != nil && rig.controller.luts.count == 4)

        draft.name = "Arena"
        await rig.host.saveImport()
        #expect(rig.host.card == nil && rig.camera.preview.split == .off)
        #expect(rig.host.lutInUse == "Arena" && rig.host.message?.title == "LUT «Arena» in uso")
    }

    @Test("import: every refusal has its reason, and the LUT in use stays")
    func importRefused() async throws {
        let rig = try await Self.opened()
        await rig.host.choose(lut: BuiltInLUT.warm.rawValue)
        func reason(_ url: URL) async -> String {
            rig.host.importLUT(url)
            await Self.until("answered") { if case .refused = rig.host.card { true } else { false } }
            guard case .refused(let reason) = rig.host.card else { return "" }
            return reason
        }
        #expect(await reason(try file("foto.jpg", Data([1]), in: rig)).contains("non è un file .cube"))
        let lines = String(decoding: cube, as: UTF8.self).split(separator: "\n")
        let half = Data(lines.prefix(lines.count / 2).joined(separator: "\n").utf8)
        #expect(await reason(try file("meta.cube", half, in: rig)).contains("incompleto"))
        #expect(
            await reason(try file("curva.cube", Data("LUT_1D_SIZE 2\n0 0 0\n1 1 1\n".utf8), in: rig)).contains("LUT 1D"))
        #expect(await reason(rig.folder.appendingPathComponent("sparito.cube")).contains("iOS non ha aperto"))
        #expect(rig.host.lutInUse == "Caldo")
        rig.host.dismissCard()
        rig.host.picked(.failure(CocoaError(.fileReadUnknown)))
        #expect(rig.host.card != nil, "a picker that fails is said too")
    }

    @Test("«Annulla» while reading: the file that arrives later opens nothing")
    func importCancelled() async throws {
        let rig = try await Self.opened()
        rig.host.importLUT(try file("a.cube", cube, in: rig))
        rig.host.dismissCard()
        try await Task.sleep(for: .milliseconds(400))
        #expect(rig.host.card == nil && rig.camera.preview.split == .off)
    }

    @Test("recording: a card closes and nothing new is made; choosing and comparing go on")
    func whileRecording() async throws {
        let rig = try await Self.opened()
        rig.host.importLUT(try file("a.cube", cube, in: rig))
        await Self.until("read") { if case .importing = rig.host.card { true } else { false } }
        await rig.host.record()
        #expect(rig.host.isRecording && rig.host.card == nil && rig.camera.preview.split == .off)
        rig.host.panel = .lut
        await rig.host.choose(lut: BuiltInLUT.warm.rawValue)
        rig.host.toggleCompare()
        #expect(rig.host.isComparing)
        rig.host.pickLUT()
        #expect(!rig.host.isPickingLUT)
        #expect(rig.host.message?.detail?.contains("Mentre registri") == true)
        rig.host.importLUT(try file("b.cube", cube, in: rig))
        #expect(rig.host.card == nil)
        await rig.host.toggleRecording()
        #expect(rig.host.panel == .lut, "a panel does not close by itself")
    }

    @Test("the card is there again after the app was away, with its picture")
    func cardSurvivesTheBackground() async throws {
        let rig = try await Self.opened()
        rig.host.importLUT(try file("a.cube", cube, in: rig))
        await Self.until("read") { if case .importing = rig.host.card { true } else { false } }
        rig.host.scene(isActive: false, isBackground: true)
        await rig.host.settled()
        #expect(!rig.host.isOpen)
        rig.host.scene(isActive: true, isBackground: false)
        await rig.host.settled()
        guard case .importing = rig.host.card, case .candidate = rig.camera.preview.split else { throw TestFailure() }
    }

    @Test("delete: says the presets that lose it, and that the camera goes to «Nessuno»")
    func deleting() async throws {
        let rig = try await Self.opened()
        let item = try await rig.controller.saveLUT(LUTRecipe().table(), named: "Il mio 1", origin: .created)
        #expect(rig.host.deleteText(lut: item) == "I video già registrati non cambiano.")
        _ = try await rig.controller.use { _ = try $0.create(named: "Interviste") }
        #expect(
            rig.host.deleteText(lut: item)
                == "È usato nel preset «Interviste», che resterà senza LUT. I video già registrati non cambiano.")
        _ = try await rig.controller.use { _ = try $0.create(named: "Ingressi") }
        #expect(rig.host.deleteText(lut: item).hasPrefix("È usato nei preset «Interviste» e «Ingressi», che resteranno"))
        await rig.host.delete(lut: item)
        #expect(rig.settings.lutID == nil)
        #expect(rig.host.message?.detail == "Era in uso: la camera passa a «Nessuno».")
    }

    @Test("rename, duplicate, export: done or refused, always said; on the pages as a message of the app")
    func list() async throws {
        let rig = try await Self.opened()
        let item = try await rig.controller.saveLUT(LUTRecipe().table(), named: "Il mio 1", origin: .created)
        rig.model.sheet = .settings
        #expect(await rig.host.rename(lut: item, to: "Freddo") == "C'è già un LUT «Freddo». Scegli un altro nome.")
        #expect(await rig.host.rename(lut: item, to: "Palazzetto") == nil)
        #expect(rig.model.toast.current?.text == "LUT rinominato")
        let renamed = try #require(rig.controller.luts.first { $0.id == item.id })
        await rig.host.duplicate(lut: renamed)
        #expect(rig.model.toast.current?.text == "Creato «Palazzetto 2»")
        let file = try #require(await rig.host.export(lut: renamed))
        #expect(file.lastPathComponent == "Palazzetto.cube")
        // A slow receiver may still read it after the sheet is gone: it stays
        // until the next one.
        let second = try #require(await rig.host.export(lut: renamed))
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(FileManager.default.fileExists(atPath: second.path))
        await rig.host.delete(lut: renamed)
        #expect(await rig.host.export(lut: renamed) == nil)
        #expect(rig.model.toast.current?.kind == .refused)
    }

    @Test("a tile for every LUT, also with the camera closed; the picture of the camera never enters it")
    func tiles() async throws {
        let rig = try await Self.opened()
        rig.host.scene(isActive: false, isBackground: true)
        await rig.host.settled()
        #expect(rig.controller.state != .ready)
        for id in [nil] + rig.controller.luts.map(\.id) {
            await rig.controller.makePicture(of: id)
            #expect(rig.controller.pictures.image(for: id) != nil)
        }
    }

    @Test("iOS gives a .cube a type, and the picker asks for that one")
    func cubeType() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).cube")
        try Data([1]).write(to: url)
        let type = try #require(try url.resourceValues(forKeys: [.contentTypeKey]).contentType)
        #expect(UTType.cubeFiles.contains { type.conforms(to: $0) })
        #expect(!UTType.cubeFiles.contains(.data))
    }

    @Test("a LUT whose file is damaged, or that is gone: the pill warns, and it is said once")
    func missingLUT() async throws {
        var id = ""
        let rig = try await Self.opened(messageSeconds: 0.3) { library, folder in
            id = try library.add(LUTRecipe().table(), named: "Arena", origin: .imported).id
            try Data([1, 2, 3]).write(to: folder.appendingPathComponent("LUT/\(id).lut"))
        }
        #expect(rig.host.lutWarning == nil)
        await rig.host.change { $0.lutID = id }
        await Self.until("said") { rig.host.notice?.title == "Il LUT «Arena» non si può leggere" }
        #expect(rig.host.notice?.detail?.hasPrefix("Si registra senza LUT.") == true)
        #expect(rig.host.lutInUse == "Arena" && rig.host.lutWarning == "non si può leggere, si registra senza LUT")
        await Self.until("once") { rig.host.message == nil }
        await rig.host.change { $0.iso = .fixed(800) }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(rig.host.message == nil, "not at every change")
        await rig.host.change { $0.lutID = "gone" }
        await Self.until("gone") { rig.host.notice?.title == "Il LUT scelto non c'è più" }
        #expect(rig.host.lutInUse == "LUT eliminato" && rig.host.lutWarning != nil)
        await rig.host.choose(lut: BuiltInLUT.warm.rawValue)
        #expect(rig.host.lutWarning == nil && rig.host.lutInUse == "Caldo")
        // Under the settings nobody reads it: it waits.
        await Self.until("clear") { rig.host.message == nil }
        rig.model.sheet = .settings
        await rig.host.change { $0.lutID = "gone" }
        try? await Task.sleep(for: .milliseconds(500))
        #expect(rig.host.message == nil)
        rig.model.sheet = nil
        await Self.until("on the camera") { rig.host.notice?.title == "Il LUT scelto non c'è più" }
    }

    @Test("«Annulla» while a file is waited for: the reading ends at once")
    func cancelledReading() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wait-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = try file("late.cube", cube, in: folder)
        // Somebody is writing it, as iCloud does while it comes down.
        let isHeld = DispatchSemaphore(value: 0)
        let letGo = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: nil) { _ in
                isHeld.signal()
                _ = letGo.wait(timeout: .now() + 4)
            }
        }
        await withCheckedContinuation { done in
            DispatchQueue.global().async {
                isHeld.wait()
                done.resume()
            }
        }
        let reading = Task { await CameraHost.read(url) }
        try await Task.sleep(for: .milliseconds(300))
        let start = Date()
        reading.cancel()
        _ = await reading.value
        #expect(Date().timeIntervalSince(start) < 1, "it did not wait for the writer")
        letGo.signal()
        guard case .success = await CameraHost.read(url) else { throw TestFailure() }
    }

    // MARK: - PRO

    /// What the tools leave to a panel on an iPhone SE lying down.
    @Test("the white on a small phone lying down: its slider has room for the finger")
    func whiteOnASmallPhone() async throws {
        let rig = try await Self.opened()
        rig.host.control = .whiteBalance
        let layout = CameraLayout(
            size: CGSize(width: 667, height: 375), insets: EdgeInsets(), orientation: .landscapeRight)
        let room = layout.overlay.width - layout.toolsWidth - 30
        let page = UIHostingController(
            rootView: ProPanel(host: rig.host, controller: rig.controller).frame(width: room, height: 200))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 667, height: 375))
        window.rootViewController = page
        window.isHidden = false
        window.layoutIfNeeded()
        await Self.until("a slider") { Self.slider(in: page.view) != nil }
        let width = try #require(Self.slider(in: page.view)).frame.width
        #expect(width >= 120, "\(width)")
        let panel = UIHostingController(rootView: ProPanel(host: rig.host, controller: rig.controller))
        let whole = panel.sizeThatFits(in: CGSize(width: room, height: 300)).width
        #expect(whole <= room, "it covers the buttons at its sides: \(whole)")
        window.isHidden = true
    }

    /// 375 pt: an iPhone SE upright, with the largest text of the camera.
    @Test("upright on a small phone: the tools and the values of the Kelvin are all inside")
    func smallPhoneUpright() async throws {
        let rig = try await Self.opened()
        await rig.host.choose(lut: BuiltInLUT.blackAndWhite.rawValue)
        let tools = UIHostingController(
            rootView: ToolsBar(host: rig.host, controller: rig.controller).environment(\.dynamicTypeSize, .xLarge))
        let width = tools.sizeThatFits(in: CGSize(width: 355, height: 100)).width
        #expect(width <= 355, "\(width)")
        await rig.host.change { $0.lutID = "gone" }
        #expect(rig.host.lutWarning != nil)
        let warned = UIHostingController(
            rootView: ToolsBar(host: rig.host, controller: rig.controller).environment(\.dynamicTypeSize, .xLarge))
        let wider = warned.sizeThatFits(in: CGSize(width: 355, height: 100)).width
        #expect(wider <= 355, "with the triangle: \(wider)")
        rig.host.control = .whiteBalance
        let panel = UIHostingController(
            rootView: ProPanel(host: rig.host, controller: rig.controller)
                .environment(\.dynamicTypeSize, .xLarge))
        #expect(panel.sizeThatFits(in: CGSize(width: 375, height: 600)).width <= 375)
    }

    private static func slider(in view: UIView) -> UISlider? {
        view as? UISlider ?? view.subviews.lazy.compactMap { slider(in: $0) }.first
    }

    @Test("a slider that goes away under the finger lets the picture go")
    func sliderTakenAway() async throws {
        var log: [String] = []
        func slider(_ name: String) -> AnyView {
            AnyView(
                ValueSlider(
                    name: name, value: 0.5, text: "", touched: { log.append("touched") }, moved: { _ in },
                    left: { log.append("left") }
                ).id(name))
        }
        func find(_ view: UIView) -> UISlider? {
            view as? UISlider ?? view.subviews.lazy.compactMap(find).first
        }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let page = UIHostingController(rootView: slider("ISO"))
        window.rootViewController = page
        window.isHidden = false
        defer { window.isHidden = true }
        await Self.until("made") { find(page.view) != nil }
        let first = try #require(find(page.view))
        first.sendActions(for: .touchDown)
        #expect(log == ["touched"])
        page.rootView = slider("Tempo")
        await Self.until("let go") { log == ["touched", "left"] }
        // One nobody touches says nothing.
        page.rootView = AnyView(EmptyView())
        await Self.until("gone") { find(page.view) == nil }
        try await Task.sleep(for: .milliseconds(100))
        #expect(log == ["touched", "left"])
    }

    @Test("a slider: the light of before is kept first, the last value counts, then it is whole again")
    func lightOfBefore() async throws {
        let rig = try await Self.opened()
        rig.host.panel = .pro
        rig.host.touch(.iso)
        for iso in stride(from: Float(700), through: 1600, by: 100) { rig.host.slide("iso") { $0.iso = .fixed(iso) } }
        await rig.host.slid()
        #expect(rig.settings.iso == .fixed(1600))
        #expect(rig.camera.preview.split == .before)
        #expect(rig.controller.comparison?.left == "Prima · ISO 640", "\(String(describing: rig.controller.comparison))")
        #expect(rig.controller.comparison?.right == "Adesso · ISO 1600")
        #expect(rig.camera.look.before.gain == 1 && rig.camera.look.light.gain > 1.5, "kept before the first change")
        rig.host.slide("iso") { $0.iso = .fixed(800) }
        rig.host.letGo()
        await rig.host.touching?.value
        #expect(rig.settings.iso == .fixed(800) && rig.camera.preview.split == .off)
        rig.host.touch(.shutter)
        await rig.host.touching?.value
        #expect(rig.camera.preview.split == .before)
        rig.host.panel = nil
        #expect(rig.camera.preview.split == .off, "a panel that closes under the finger")
    }

    @Test("a Kelvin with one tap: fixed at once, split for a moment, whole again; another tap starts the moment again")
    func quickKelvin() async throws {
        let rig = try await Self.opened(compareSeconds: 0.6)
        #expect(rig.host.quickKelvins == [3200, 4000, 4500, 5600, 6500])
        rig.host.panel = .pro
        rig.host.control = .whiteBalance
        rig.host.use(kelvin: 3200)
        await rig.host.slid()
        #expect(rig.settings.whiteBalance == .fixed(WhiteBalance(kelvin: 3200)))
        #expect(rig.controller.comparison?.left == "Prima · 5000 K" && rig.controller.comparison?.right == "Adesso · 3200 K")
        #expect(rig.camera.preview.split == .before)
        try await Task.sleep(for: .milliseconds(400))
        rig.host.use(kelvin: 5600)
        await rig.host.slid()
        try await Task.sleep(for: .milliseconds(400))
        #expect(rig.controller.comparison?.left == "Prima · 5000 K", "the first one, and still split")
        #expect(rig.controller.comparison?.right == "Adesso · 5600 K")
        await Self.until("whole by itself") { rig.camera.preview.split == .off }
        #expect(rig.settings.whiteBalance == .fixed(WhiteBalance(kelvin: 5600)))
    }

    @Test("the tint is kept; a finger on the slider ends the moment, and leaving it makes the picture whole")
    func quickKelvinThenSlider() async throws {
        let rig = try await Self.opened(compareSeconds: 0.3)
        await rig.host.change { $0.whiteBalance = .fixed(WhiteBalance(kelvin: 6000, tint: 12)) }
        rig.host.panel = .pro
        rig.host.use(kelvin: 4000)
        rig.host.touch(.whiteBalance)
        await rig.host.touching?.value
        try await Task.sleep(for: .milliseconds(600))
        #expect(rig.camera.preview.split == .before, "the finger is still there")
        #expect(rig.settings.whiteBalance == .fixed(WhiteBalance(kelvin: 4000, tint: 12)))
        rig.host.letGo()
        await rig.host.touching?.value
        #expect(rig.camera.preview.split == .off)
        rig.host.use(kelvin: 3200)
        await rig.host.touching?.value
        rig.host.panel = nil
        #expect(rig.camera.preview.split == .off, "closed at once with the panel")
        await rig.host.slid()
        #expect(rig.settings.whiteBalance == .fixed(WhiteBalance(kelvin: 3200, tint: 12)))
    }

    @Test("«Registra» right after a Kelvin with one tap: the picture is whole at once")
    func quickKelvinThenRecord() async throws {
        let rig = try await Self.opened(compareSeconds: 60)
        rig.host.panel = .pro
        rig.host.use(kelvin: 3200)
        await rig.host.slid()
        #expect(rig.camera.preview.split == .before)
        await rig.host.record()
        #expect(rig.host.isRecording)
        #expect(rig.camera.preview.split == .off && rig.controller.comparison == nil)
        #expect(rig.settings.whiteBalance == .fixed(WhiteBalance(kelvin: 3200)))
        await rig.host.toggleRecording()
    }

    @Test("a Kelvin with one tap while recording: whole picture, same recording")
    func quickKelvinWhileRecording() async throws {
        let rig = try await Self.opened()
        await rig.host.record()
        rig.host.panel = .pro
        rig.host.use(kelvin: 4500)
        await rig.host.slid()
        #expect(rig.settings.whiteBalance == .fixed(WhiteBalance(kelvin: 4500)))
        #expect(rig.camera.preview.split == .off && rig.controller.comparison == nil)
        #expect(rig.host.isRecording)
        await rig.host.toggleRecording()
    }

    @Test("«Auto» and fixed, from the value of now; while recording too")
    func fixing() async throws {
        let rig = try await Self.opened()
        #expect(!rig.host.isAnythingFixed && rig.host.fixedText == "Tutto automatico")
        await rig.host.setFixed(.shutter, true)
        #expect(rig.settings.shutter == .fixed(0.01) && rig.host.isAnythingFixed)
        #expect(rig.host.fixedText == "Tempo 1/100")
        await rig.host.record()
        await rig.host.setFixed(.whiteBalance, true)
        #expect(rig.settings.whiteBalance == .fixed(WhiteBalance(kelvin: 5000)))
        await rig.host.setFixed(.whiteBalance, false)
        await rig.host.setFixed(.shutter, false)
        #expect(!rig.host.isAnythingFixed)
        await rig.host.toggleRecording()
    }

    @Test("the settings with the camera closed: the ISO can be fixed, and is the one of the panel")
    func isoFromTheSettings() async throws {
        let rig = try await Self.opened()
        rig.model.isEveningMode = true
        await Self.until("closed") { !rig.host.isOpen }
        #expect(rig.host.limits != nil)
        await rig.host.setFixed(.iso, true)
        #expect(rig.settings.iso.value.map { abs($0 - 640) < 40 } == true, "\(rig.settings.iso)")
        rig.host.slide("iso") { $0.iso = .fixed(1250) }
        await rig.host.slid()
        rig.model.isEveningMode = false
        await Self.until("open") { rig.controller.state == .ready }
        #expect(rig.controller.text(.iso) == "1250")
    }

    @Test("a control without values stays on «Auto», and says so")
    func notReady() async throws {
        let rig = try await Self.opened()
        // A refusal of before is not the reason.
        await rig.host.record()
        await rig.host.change { $0.wantedFPS = 60 }
        #expect(rig.controller.refusal != nil)
        await rig.host.toggleRecording()
        rig.model.isEveningMode = true
        rig.model.sheet = .settings
        await Self.until("closed") { !rig.host.isOpen && rig.controller.state == .off }
        await rig.host.setFixed(.focus, true)
        #expect(rig.settings.focus == .auto)
        #expect(rig.model.toast.current?.text.hasPrefix("Resta su Auto") == true)
    }

    @Test("under the slider: what is not as chosen, then the lights, then what it is for")
    func lines() async throws {
        let rig = try await Self.opened()
        #expect(rig.host.line(for: .iso).text == "Più alto = più luce ma più grana.")
        #expect(rig.host.line(for: .shutter).text == "Antisfarfallio: su Auto usa 1/50 e 1/100.")
        await rig.host.change { $0.iso = .fixed(1600) }
        #expect(rig.host.line(for: .iso).isWarning && rig.host.line(for: .iso).text.contains("lampeggiare"))
        await rig.host.change { $0.shutter = .fixed(1 / 500) }
        var shutter = rig.host.line(for: .shutter)
        #expect(shutter.isWarning && shutter.text == "1/500 può lampeggiare con le luci a 50 Hz", "\(shutter.text)")
        #expect(!rig.controller.isLimited(.shutter) && rig.controller.text(.shutter) == "1/500")
        await rig.host.change { $0.shutter = .fixed(1 / 50) }
        #expect(!rig.host.line(for: .shutter).isWarning)
        await rig.host.change { $0.wantedFPS = 60 }
        shutter = rig.host.line(for: .shutter)
        #expect(
            shutter.isWarning && shutter.text == "Hai scelto 1/50, qui si usa 1/60: può lampeggiare con le luci a 50 Hz.",
            "\(shutter.text)")
        await rig.host.change { $0.antiflicker = .hz60 }
        #expect(rig.host.line(for: .shutter).text.hasPrefix("Hai scelto 1/50, qui si usa 1/60: di più"))
        await rig.host.change { $0.antiflicker = .off; $0.shutter = .fixed(1 / 500) }
        #expect(rig.host.line(for: .shutter).text.hasPrefix("Più breve"))
    }

    @Test("a tap with the focus fixed is of the light only")
    func lightOnly() async throws {
        let rig = try await Self.opened()
        await rig.host.focus(at: SIMD2(0.5, 0.5), locked: false)
        #expect(rig.host.focusMark?.isLightOnly == false)
        await rig.host.setFixed(.focus, true)
        await rig.host.focus(at: SIMD2(0.5, 0.5), locked: false)
        #expect(rig.host.focusMark?.isLightOnly == true)
    }

    // MARK: - Create

    @Test("«Crea il tuo LUT»: the picture follows the sliders; a refused name stays; saved, it is in use")
    func create() async throws {
        let rig = try await Self.opened()
        rig.model.sheet = .settings
        rig.host.createLUT()
        #expect(rig.model.sheet == nil, "it is made on the camera")
        guard case .creating(let draft) = rig.host.card else { throw TestFailure() }
        #expect(draft.name == "Il mio 1")
        rig.host.adjust(draft, .contrast, to: 30)
        await Self.until("the right half") { rig.controller.comparison?.right == "Dopo" }
        #expect(draft.recipe.contrast == 30)
        rig.host.start(draft, from: BuiltInLUT.warm.rawValue)
        draft.name = "Caldo"
        await rig.host.saveCreated()
        #expect(draft.problem?.isEmpty == false && rig.host.card != nil, "the name of another")
        draft.name = "Sala"
        await rig.host.saveCreated()
        #expect(rig.host.card == nil && rig.controller.comparison == nil)
        #expect(rig.host.lutInUse == "Sala" && rig.host.message?.title == "LUT «Sala» in uso")
    }

    @Test("«Azzera» takes the sliders back; away and back, the card and its picture are there; recording, none")
    func createStays() async throws {
        let rig = try await Self.opened()
        rig.host.createLUT()
        guard case .creating(let draft) = rig.host.card else { throw TestFailure() }
        rig.host.adjust(draft, .lights, to: -40)
        rig.host.scene(isActive: false, isBackground: true)
        await rig.host.settled()
        #expect(!rig.host.isOpen)
        rig.host.scene(isActive: true, isBackground: false)
        await rig.host.settled()
        #expect(rig.host.card != nil && draft.recipe.lights == -40)
        await Self.until("its picture") { rig.controller.comparison?.right == "Dopo" }
        rig.host.reset(draft)
        #expect(draft.recipe.isZero)
        rig.host.dismissCard()
        #expect(rig.controller.comparison == nil && rig.controller.luts.allSatisfy { $0.origin != .created })
        await rig.host.record()
        rig.host.createLUT()
        #expect(rig.host.card == nil && rig.host.message?.title == "Non adesso")
        await rig.host.toggleRecording()
    }

    // MARK: - Presets

    @Test("a new preset is in use; a change adds the asterisk; saved or taken back, it goes")
    func presets() async throws {
        let rig = try await Self.opened()
        #expect(rig.host.presetSpoken == "Nessuno")
        rig.host.askNewPreset()
        guard case .newPreset = rig.host.card else { throw TestFailure() }
        #expect(await rig.host.createPreset(named: "  ") == "Scrivi un nome.")
        #expect(await rig.host.createPreset(named: "Interno") == nil)
        rig.host.dismissCard()
        #expect(rig.host.message?.title == "Preset «Interno» salvato")
        #expect(await rig.host.createPreset(named: "Interno")?.hasPrefix("C'è già") == true)
        await rig.host.change { $0.iso = .fixed(1600) }
        #expect(rig.host.presetSpoken == "Interno, modificato")
        await rig.host.revertPreset()
        #expect(rig.settings.iso == .auto && rig.host.presetSpoken == "Interno")
        #expect(rig.host.message?.title == "«Interno» come l'hai salvato")
        await rig.host.change { $0.iso = .fixed(800) }
        await rig.host.savePreset()
        #expect(rig.host.presetSpoken == "Interno" && rig.controller.book.presets[0].settings.iso == .fixed(800))
        #expect(rig.host.message?.title == "Preset «Interno» aggiornato")
    }

    @Test("a change of preset with unsaved values: «Annulla» brings them back")
    func undo() async throws {
        let rig = try await Self.opened()
        _ = await rig.host.createPreset(named: "Uno")
        _ = await rig.host.createPreset(named: "Due")
        let one = rig.controller.book.presets[0]
        await rig.host.use(one)
        #expect(rig.host.pendingUndo == nil && rig.host.message?.title == "«Uno» in uso", "nothing was lost")
        await rig.host.change { $0.iso = .fixed(1600) }
        await rig.host.use(rig.controller.book.presets[1])
        #expect(rig.host.notice?.action == .undo && rig.settings.iso == .auto)
        #expect(rig.host.notice?.detail == "Le modifiche fatte su «Uno» non sono salvate.")
        await rig.host.undoPreset()
        #expect(rig.settings.iso == .fixed(1600) && rig.host.presetSpoken == "Uno, modificato")
        #expect(rig.host.notice?.title == "Tornano i valori di prima")
    }

    @Test("values of no preset: «Annulla» brings them back too")
    func undoWithoutAPreset() async throws {
        let rig = try await Self.opened()
        _ = await rig.host.createPreset(named: "Uno")
        await rig.host.delete(preset: rig.controller.book.presets[0])
        _ = await rig.host.createPreset(named: "Due")
        await rig.host.change { $0.iso = .fixed(1600) }
        await rig.host.savePreset()
        await rig.host.duplicate(preset: rig.controller.book.presets[0])
        await rig.host.delete(preset: rig.controller.book.presets[0])
        #expect(rig.controller.book.active == nil)
        await rig.host.change { $0.iso = .fixed(400) }
        await rig.host.use(rig.controller.book.presets[0])
        #expect(rig.host.notice?.action == .undo && rig.settings.iso == .fixed(1600))
        #expect(rig.host.notice?.detail == "I valori di prima non erano in un preset.")
        await rig.host.undoPreset()
        #expect(rig.settings.iso == .fixed(400) && rig.controller.book.active == nil)
    }

    @Test("a third preset while «Annulla» is offered: it names the one in use, and brings back the first")
    func undoAcrossTwo() async throws {
        let rig = try await Self.opened()
        for name in ["Uno", "Due", "Tre"] { _ = await rig.host.createPreset(named: name) }
        let presets = rig.controller.book.presets
        await rig.host.use(presets[0])
        await rig.host.change { $0.iso = .fixed(1600) }
        await rig.host.use(presets[1])
        await rig.host.use(presets[2])
        #expect(rig.host.notice?.title == "«Tre» in uso" && rig.host.notice?.action == .undo)
        #expect(rig.host.notice?.detail == "Le modifiche fatte su «Uno» non sono salvate.")
        await rig.host.undoPreset()
        #expect(rig.settings.iso == .fixed(1600) && rig.host.presetSpoken == "Uno, modificato")
    }

    @Test("two things to say while «Annulla» is offered: both are said, in order")
    func twoWaiting() async throws {
        let rig = try await Self.opened(messageSeconds: 0.3, undoSeconds: 0.3)
        _ = await rig.host.createPreset(named: "Uno")
        await rig.host.change { $0.iso = .fixed(1600) }
        await rig.host.use(rig.controller.book.presets[0])
        rig.host.tell(CameraNotice(tone: .good, title: "a", detail: nil))
        rig.host.tell(CameraNotice(tone: .good, title: "b", detail: nil))
        #expect(rig.host.notice?.action == .undo)
        await Self.until("a") { rig.host.message?.title == "a" }
        await Self.until("b") { rig.host.message?.title == "b" }
    }

    @Test("«Annulla» goes away by itself, and what waited is said; a recording ends it")
    func undoEnds() async throws {
        let rig = try await Self.opened(undoSeconds: 0.3)
        _ = await rig.host.createPreset(named: "Uno")
        await rig.host.change { $0.iso = .fixed(1600) }
        await rig.host.use(rig.controller.book.presets[0])
        #expect(rig.host.undoNotice != nil)
        await Self.until("over") { rig.host.undoNotice == nil }
        #expect(rig.host.pendingUndo == nil)
        await rig.host.change { $0.iso = .fixed(1600) }
        await rig.host.use(rig.controller.book.presets[0])
        await rig.host.record()
        #expect(rig.host.pendingUndo == nil && rig.host.undoNotice == nil)
        await rig.host.toggleRecording()
    }

    @Test("while «Annulla» is offered every tap has its answer at once, «Ferma» too, and it comes back after them")
    func undoAndTheRest() async throws {
        let rig = try await Self.opened(messageSeconds: 0.4)
        _ = await rig.host.createPreset(named: "Uno")
        await rig.host.record()
        await rig.host.change { $0.iso = .fixed(1600) }
        await rig.host.use(rig.controller.book.presets[0])
        await rig.host.toggleRecording()
        await Self.until("closed") { rig.controller.lastClosed != nil }
        await Self.until("the answer to «Ferma»") { rig.host.notice?.title.hasPrefix("Video salvato") == true }
        await Self.until("offered") { rig.host.notice?.action == .undo }
        rig.host.toggleCompare()
        #expect(rig.host.notice?.title == "Niente da confrontare", "the answer to a tap")
        await Self.until("offered again") { rig.host.notice?.action == .undo }
        await rig.host.undoPreset()
        #expect(rig.host.notice?.title == "Tornano i valori di prima")
    }

    @Test("recording: a preset of another format is refused, with the reason; nothing new is made")
    func presetsWhileRecording() async throws {
        let rig = try await Self.opened()
        _ = await rig.host.createPreset(named: "Uno")
        await rig.host.change { $0.wantedFPS = 60 }
        _ = await rig.host.createPreset(named: "Due")
        await rig.host.record()
        await rig.host.use(rig.controller.book.presets[0])
        #expect(rig.host.message?.tone == .bad && rig.host.message?.detail?.isEmpty == false)
        #expect(rig.host.presetSpoken == "Due" && rig.settings.wantedFPS == 60)
        rig.host.askNewPreset()
        #expect(rig.host.card == nil && rig.host.message?.title == "Non adesso")
        await rig.host.toggleRecording()
    }

    @Test("rename, duplicate, delete of a preset: done or refused, always said")
    func presetList() async throws {
        let rig = try await Self.opened()
        _ = await rig.host.createPreset(named: "Uno")
        rig.model.sheet = .settings
        let one = rig.controller.book.presets[0]
        #expect(await rig.host.rename(preset: one, to: "") == "Scrivi un nome.")
        #expect(await rig.host.rename(preset: one, to: "Sala") == nil)
        #expect(rig.model.toast.current?.text == "Preset rinominato")
        await rig.host.duplicate(preset: rig.controller.book.presets[0])
        #expect(rig.controller.book.presets.map(\.name) == ["Sala", "Sala 2"])
        await rig.host.delete(preset: rig.controller.book.presets[0])
        #expect(rig.model.toast.current?.text == "Preset «Sala» eliminato" && rig.host.presetSpoken == "Nessuno")
        await rig.host.delete(preset: one)
        #expect(rig.model.toast.current?.text == "Non cambiato. Il preset non c'è più.")
    }

    // MARK: - Aids

    @Test("the aids: on one by one, remembered, also while recording; the levels stop with the aid")
    func aids() async throws {
        let rig = try await Self.opened()
        rig.host.panel = .aids
        rig.controller.setAids { $0.zebra = true }
        #expect(rig.camera.preview.zebra && !rig.camera.preview.peaking)
        await rig.host.record()
        #expect(rig.host.panel == .aids, "it works while recording")
        rig.controller.setAids { $0.audio = true }
        await Self.until("levels") { rig.controller.live.audio.count == 2 }
        await rig.host.toggleRecording()
        rig.controller.setAids { $0.audio = false }
        await Self.until("none") { rig.controller.live.audio.isEmpty }
        await rig.host.change { $0.wantedFPS = 120 }
        #expect(rig.controller.aidsOffText != nil && !rig.camera.preview.zebra && rig.controller.aids.zebra)
    }

    @Test(
        "the keyboard: the whole card over it when it fits, the field at least",
        arguments: [
            // Upright, 874 high, keyboard 336: 300 of card go up by 336.
            (574.0, 300.0, 120.0, 336.0, 874.0, 336.0),
            // Lying down, 402 high, keyboard 210: the field ends at 12 over it.
            (61, 280, 190, 210, 402, 71),
            // Already clear.
            (20, 100, 60, 210, 402, 0),
            (574, 300, 120, 0, 874, 0),
        ])
    func keyboard(top: Double, height: Double, field: Double, keyboard: Double, screen: Double, up: Double) {
        #expect(KeyboardDodge.offset(top: top, height: height, field: field, keyboard: keyboard, screen: screen) == up)
    }
}

struct TestFailure: Error {}
