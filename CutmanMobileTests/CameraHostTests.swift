import CutmanAppModel
import CutmanCamera
import Foundation
import Observation
import SwiftUI
import Testing
import UIKit
import os

@testable import CutmanMobile

/// The camera inside the app (T16.18.E), over the fixtures' false camera:
/// real files, no sensor.
@MainActor
@Suite("Camera host", .serialized)
struct CameraHostTests {
    private final class Outside: @unchecked Sendable {
        // @unchecked: every member is touched only under `lock`.
        private let lock = NSLock()
        private var answers: [CameraPermissions.Kind: CameraPermissions.Answer] = [
            .camera: .granted, .microphone: .granted, .photos: .granted,
        ]
        private var asked: [CameraPermissions.Kind] = []
        private var copied: [UUID] = []
        private var copyWorks = true
        private var charge = BatteryReading(percent: 80, isCharging: false)

        subscript(_ kind: CameraPermissions.Kind) -> CameraPermissions.Answer {
            get { lock.withLock { answers[kind] ?? .notAsked } }
            set { lock.withLock { answers[kind] = newValue } }
        }
        var questions: [CameraPermissions.Kind] { lock.withLock { asked } }
        var copies: [UUID] { lock.withLock { copied } }
        var canCopy: Bool { get { lock.withLock { copyWorks } } set { lock.withLock { copyWorks = newValue } } }
        var battery: BatteryReading { get { lock.withLock { charge } } set { lock.withLock { charge = newValue } } }

        func ask(_ kind: CameraPermissions.Kind) {
            lock.withLock {
                asked.append(kind)
                answers[kind] = .granted
            }
        }
        private var finished = 0
        var finishes: Int { lock.withLock { finished } }
        func finish() { lock.withLock { finished += 1 } }
        /// While on, a copy does not end.
        private var held = false
        var holdsCopies: Bool { get { lock.withLock { held } } set { lock.withLock { held = newValue } } }
        func copy(_ id: UUID) async -> Bool {
            while holdsCopies { try? await Task.sleep(for: .milliseconds(10)) }
            return lock.withLock {
                copied.append(id)
                return copyWorks
            }
        }
    }

    private struct Rig {
        let host: CameraHost
        let model: AppModel
        let camera: FixtureCamera
        let outside: Outside
        let store: RecordingStore
    }

    private func rig(
        _ outside: Outside = Outside(), memory: any KeyValueStore = InMemoryKeyValueStore(), library: LUTLibrary? = nil,
        model: AppModel = Fixture.cameraReady.makeModel(), store made: RecordingStore? = nil
    ) throws -> Rig {
        let camera = FixtureCamera(now: { Date() })
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("host-\(UUID().uuidString)")
        let store = try made ?? RecordingStore(root: root)
        let host = CameraHost(
            model: model,
            parts: CameraParts(
                makeDriver: { camera }, makeLibrary: { library }, store: store, saveCopy: { await outside.copy($0) },
                finishCopies: { outside.finish() },
                permissions: CameraPermissions(answer: { outside[$0] }, ask: { outside.ask($0) }), memory: memory,
                freeSpace: { 200_000_000_000 }, battery: { outside.battery }, isInFront: { true }, messageSeconds: 60))
        return Rig(host: host, model: model, camera: camera, outside: outside, store: store)
    }

    private func until(_ what: Comment, _ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(25)) }
        #expect(condition(), what)
    }

    @Test("«Registro errori»: one file with the app, the phone, the journal; nothing of whose it is")
    func report() async throws {
        let store = try RecordingStore(
            root: FileManager.default.temporaryDirectory.appendingPathComponent("host-\(UUID().uuidString)"))
        let host = CameraHost(
            model: Fixture.cameraReady.makeModel(),
            parts: CameraParts(
                makeDriver: { FixtureCamera(now: { Date() }) }, store: store, journal: CameraJournal(folder: store.root),
                saveCopy: { _ in true }, permissions: CameraPermissions(answer: { _ in .granted }, ask: { _ in }),
                memory: InMemoryKeyValueStore(), freeSpace: { 200_000_000_000 }, battery: { nil }))
        host.scene(isActive: true, isBackground: false)
        await host.settled()
        let file = try #require(await host.makeReport())
        let text = try String(contentsOf: file, encoding: .utf8)
        for part in ["CutManAI", "Commit: ", "iOS ", "scene active", "camera wanted", "open: camera true", "the camera is on"] {
            #expect(text.contains(part), Comment(rawValue: part))
        }
        #expect(!text.contains(UIDevice.current.name))
    }

    // MARK: - Without the regia

    @Test("regia not in use: every video goes to the gallery, whatever «Copia in galleria» says; on again, the choice is back")
    func onlyACamera() async throws {
        let rig = try await opened()
        rig.host.save(to: .noCopy)
        await rig.model.setUsesRegia(false)
        let controller = try #require(rig.host.controller)
        #expect(controller.copiesToGallery && !controller.galleryCopy)
        await rig.host.record()
        #expect(rig.store.forRegia.first?.gallery == .wanted, "written down before the first frame")
        await rig.host.toggleRecording()
        await rig.host.copied()
        #expect(rig.outside.copies == rig.store.forRegia.map(\.id))
        #expect(rig.host.message?.title == "Video salvato")
        await rig.model.setUsesRegia(true)
        #expect(controller.copiesToGallery, "«Invio automatico» went off with it")
        await rig.model.setAutoSend(true)
        #expect(!controller.copiesToGallery)
        await rig.host.record()
        await rig.host.toggleRecording()
        await rig.host.copied()
        #expect(rig.outside.copies.count == 1)
    }

    @Test("begun with the regia, closed without: the gallery gets it all the same")
    func turnedOffMeanwhile() async throws {
        let rig = try await opened()
        rig.host.save(to: .noCopy)
        await rig.host.record()
        #expect(rig.store.forRegia.first?.gallery == .off)
        await rig.model.setUsesRegia(false)
        await rig.host.toggleRecording()
        await rig.host.copied()
        #expect(rig.outside.copies.count == 1)
        #expect(rig.store.forRegia.first?.gallery != .off, "tried again if the app dies before the copy")
    }

    @Test("Photos refused and no regia: the video stays in the app, it is said, and it is copied when the permission comes")
    func onlyInTheApp() async throws {
        let outside = Outside()
        outside[.photos] = .denied
        outside.canCopy = false
        let store = try RecordingStore(
            root: FileManager.default.temporaryDirectory.appendingPathComponent("host-\(UUID().uuidString)"))
        let model = Fixture.cameraReady.makeModel(camera: CameraArchive(store: store))
        await model.setUsesRegia(false)
        let rig = try rig(outside, model: model, store: store)
        rig.host.scene(isActive: true, isBackground: false)
        await rig.host.settled()
        #expect(rig.host.message?.title == "I video restano solo nell'app")
        await rig.host.record()
        await rig.host.toggleRecording()
        await until("said") { rig.host.message?.title == "Video salvato solo nell'app" }
        #expect(rig.host.message?.detail?.contains("Impostazioni › CutManAI › Foto") == true)
        let id = try #require(rig.store.forRegia.first?.id)
        #expect(outside.finishes == 0 && rig.host.onlyInApp == 1 && store.hasMovie(id))
        outside[.photos] = .granted
        rig.host.scene(isActive: true, isBackground: false)
        await until("copied") { outside.finishes == 1 }
    }

    @Test("regia in use but silent: nothing over the picture")
    func quiet() async throws {
        let model = Fixture.cameraNoRegia.makeModel()
        await model.start(loop: false)
        #expect(model.connection == .unreachable)
        let rig = try rig(model: model)
        rig.host.scene(isActive: true, isBackground: false)
        await rig.host.settled()
        #expect(rig.host.notice == nil)
        #expect(model.connection.headline == "Cerco la regia", "the button of the connections says it")
    }

    @Test("without the regia the heat pauses nothing: there is nothing to send")
    func hotAlone() async throws {
        let rig = try await opened()
        rig.camera.happen(.pressure(.serious))
        await until("paused") { rig.model.isSendingPausedForHeat }
        await rig.model.setUsesRegia(false)
        await until("over") { !rig.model.isSendingPausedForHeat }
        #expect(rig.host.notice == nil)
    }

    // MARK: - «Invio automatico» off

    /// Over a model that sees the recordings, as the app's does.
    private func notSending(_ outside: Outside = Outside()) async throws -> Rig {
        let store = try RecordingStore(
            root: FileManager.default.temporaryDirectory.appendingPathComponent("host-\(UUID().uuidString)"))
        let model = Fixture.cameraNotSending.makeModel(camera: CameraArchive(store: store))
        let rig = try rig(outside, model: model, store: store)
        rig.host.scene(isActive: true, isBackground: false)
        await rig.host.settled()
        return rig
    }

    @Test("«Invio automatico» off: the gallery gets it, whatever «Copia in galleria» says; said only when it is there")
    func notSent() async throws {
        let rig = try await notSending()
        rig.host.save(to: .noCopy)
        #expect(rig.host.controller?.copiesToGallery == true)
        #expect(rig.host.notice == nil, "nothing over the picture")
        #expect(rig.model.sendsByHand, "a small sign on «Invii»")
        rig.outside.holdsCopies = true
        await rig.host.record()
        #expect(rig.store.forRegia.first?.gallery == .wanted)
        await rig.host.toggleRecording()
        await until("closed") { rig.host.message?.title == "Video salvato" }
        #expect(rig.host.message?.detail?.hasSuffix("va in galleria") == true)
        rig.outside.holdsCopies = false
        await rig.host.copied()
        await until("said") { rig.host.message == CameraWords.onlyInGallery }
        #expect(rig.outside.copies == rig.store.forRegia.map(\.id))
        #expect(rig.model.items.isEmpty)
        let id = try #require(rig.store.forRegia.first?.id)
        #expect(rig.store.hasMovie(id), "the false copy is not in the gallery: the only one there is")
    }

    @Test("off, and the copy fails: never «in galleria»; it is only in the app, and said")
    func notSentNorCopied() async throws {
        let rig = try await notSending()
        rig.outside.canCopy = false
        await rig.host.record()
        await rig.host.toggleRecording()
        await until("said") { rig.host.message?.title == "Video salvato solo nell'app" }
        #expect(rig.host.onlyInApp == 1)
    }

    @Test("off while recording: it goes, as it was begun; the next one does not")
    func offMeanwhile() async throws {
        let store = try RecordingStore(
            root: FileManager.default.temporaryDirectory.appendingPathComponent("host-\(UUID().uuidString)"))
        let model = Fixture.cameraReady.makeModel(camera: CameraArchive(store: store))
        let rig = try rig(model: model, store: store)
        rig.host.scene(isActive: true, isBackground: false)
        await rig.host.settled()
        await rig.host.record()
        await model.setAutoSend(false)
        await rig.host.toggleRecording()
        await rig.host.copied()
        let first = try #require(store.forRegia.first)
        #expect(model.items.contains { $0.recordingID == first.recordingID })
        #expect(rig.host.message != CameraWords.onlyInGallery)
        #expect(rig.host.message?.title.hasPrefix("Video salvato, in") == true)
        await rig.host.record()
        await model.setAutoSend(true)
        await rig.host.toggleRecording()
        await rig.host.copied()
        await until("said") { rig.host.message == CameraWords.onlyInGallery }
        let second = try #require(store.forRegia.first { $0.id != first.id })
        #expect(!model.items.contains { $0.recordingID == second.recordingID })
    }

    @Test("a recording found after a crash says that it was not sent, only when the regia is in use")
    func recoveredWords() {
        let sent = "Registrazione recuperata dopo un'interruzione: CUT_1.MOV."
        #expect(CameraWords.recovered("CUT_1.MOV", isLeftOut: false, usesRegia: true) == sent)
        #expect(CameraWords.recovered("CUT_1.MOV", isLeftOut: true, usesRegia: false) == sent)
        #expect(
            CameraWords.recovered("CUT_1.MOV", isLeftOut: true, usesRegia: true)
                == sent + " Non inviata: invio automatico spento.")
    }

    private func opened(_ outside: Outside = Outside()) async throws -> Rig {
        let rig = try rig(outside)
        rig.host.scene(isActive: true, isBackground: false)
        await rig.host.settled()
        #expect(rig.host.controller?.state == .ready)
        return rig
    }

    // MARK: - Life

    @Test("open while on screen, also under a sheet, never under a cover; the background closes it, Control Centre does not")
    func life() async throws {
        let rig = try rig()
        await rig.host.settled()
        #expect(rig.host.controller == nil, "not before the scene is on screen")

        rig.host.scene(isActive: true, isBackground: false)
        await rig.host.settled()
        #expect(rig.host.isOpen)

        rig.host.scene(isActive: false, isBackground: false)
        await rig.host.settled()
        #expect(rig.host.isOpen, "inactive is not away")

        rig.host.scene(isActive: false, isBackground: true)
        await rig.host.settled()
        #expect(!rig.host.isOpen && rig.host.controller?.state == .off)

        rig.host.scene(isActive: true, isBackground: false)
        await rig.host.settled()
        #expect(rig.host.isOpen)

        for sheet in AppSheet.allCases {
            rig.model.sheet = sheet
            try? await Task.sleep(for: .milliseconds(30))
            await rig.host.settled()
            #expect(rig.host.isOpen, "a sheet is over it: the picture stays")
        }
        rig.model.sheet = nil
        rig.host.scanner(isShown: true)
        await rig.host.settled()
        #expect(!rig.host.isOpen, "the scanner has its own session")
        rig.host.scanner(isShown: false)
        await until("back") { rig.host.isOpen }
        rig.model.isEveningMode = true
        await until("«modalità serata»") { !rig.host.isOpen }
    }

    @Test("permissions: explained first, asked in order; a refused camera comes back by itself")
    func permissions() async throws {
        let outside = Outside()
        for kind in CameraPermissions.Kind.allCases { outside[kind] = .notAsked }
        let rig = try rig(outside)
        rig.host.scene(isActive: true, isBackground: false)
        await rig.host.settled()
        #expect(rig.host.access == .explain && !rig.host.isOpen && outside.questions.isEmpty)
        await rig.host.askPermissions()
        await rig.host.settled()
        #expect(outside.questions == [.camera, .microphone, .photos])
        #expect(rig.host.access == .ready && rig.host.isOpen)

        let refused = Outside()
        refused[.camera] = .denied
        let other = try self.rig(refused)
        other.host.scene(isActive: true, isBackground: false)
        await other.host.settled()
        #expect(other.host.access == .refused && !other.host.isOpen)
        refused[.camera] = .granted
        other.host.scene(isActive: true, isBackground: false)
        await other.host.settled()
        #expect(other.host.isOpen, "back from Settings")
    }

    @Test("without microphone and photos it records, and says what is missing")
    func missingPermissions() async throws {
        let outside = Outside()
        outside[.microphone] = .denied
        outside[.photos] = .denied
        let rig = try await opened(outside)
        #expect(rig.host.message?.title == "Senza copia in galleria")
        #expect(rig.host.controller?.active?.hasAudio == false)
        await rig.host.record()
        #expect(rig.host.controller?.state == .recording)
        await rig.host.toggleRecording()
        #expect(rig.store.forRegia.first?.state == .finished)
    }

    // MARK: - Under a sheet

    @Test("a sheet over a recording: it goes on; what comes meanwhile waits, what lasts is in the sheet")
    func recordingUnderASheet() async throws {
        let rig = try await opened()
        await rig.host.record()
        rig.model.sheet = .transfers
        await rig.host.settled()
        #expect(rig.host.isOpen && rig.host.controller?.state == .recording)
        #expect(rig.host.lastingNotice == nil)
        rig.host.tell(CameraNotice(tone: .warning, title: "Una cosa"))
        #expect(rig.host.message == nil, "nobody would read it")
        rig.camera.happen(.pressure(.serious))
        await until("hot") { rig.host.lastingNotice?.title == "Telefono caldo: invio in pausa" }
        rig.model.sheet = nil
        await until("its turn") { rig.host.message?.title == "Una cosa" }
        await rig.host.toggleRecording()
    }

    @Test("a cut takes the sheet away: its card is on the camera")
    func cutUnderASheet() async throws {
        let rig = try await opened()
        await rig.host.record()
        rig.model.sheet = .settings
        rig.camera.happen(.interrupted(.phoneCall))
        await until("the card") { rig.host.cut != nil }
        #expect(rig.model.sheet == nil)
    }

    @Test("minutes left: from the free space, and others with another format")
    func minutesLeft() async throws {
        let rig = try await opened()
        await rig.host.change { $0.resolution = .uhd4K }
        let large = try #require(rig.host.controller?.minutesLeft)
        await rig.host.change { $0.resolution = .hd1080 }
        let small = try #require(rig.host.controller?.minutesLeft)
        #expect(large > 0 && small > large, "\(small) \(large)")
    }

    // MARK: - Recording

    @Test("stop: the file is closed, copied and said; the screen turns again only then")
    func stop() async throws {
        let rig = try await opened()
        #expect(ScreenOrientation.allowed == .allButUpsideDown)
        await rig.host.toggleRecording()
        #expect(rig.host.isRecording)
        #expect(ScreenOrientation.allowed == .portrait, "held as it was at the start")
        await rig.host.toggleRecording()
        await until("said") { rig.host.message != nil }
        #expect(rig.host.message?.title.hasPrefix("Video salvato") == true)
        await rig.host.copied()
        let item = try #require(rig.store.forRegia.first)
        #expect(item.state == .finished && rig.outside.copies == [item.id])
        await until("free again") { ScreenOrientation.allowed == .allButUpsideDown }
        #expect(rig.host.cut == nil)
    }

    @Test("a copy that fails is said")
    func failedCopy() async throws {
        let rig = try await opened()
        rig.outside.canCopy = false
        await rig.host.record()
        await rig.host.toggleRecording()
        await until("said") { rig.host.message?.title == "Video salvato, ma non in galleria" }
    }

    @Test("the failed copy is said when it can be read: after the card, and not in the background")
    func failedCopyWaits() async throws {
        let title = "Video salvato, ma non in galleria"
        let rig = try await opened()
        rig.outside.canCopy = false
        await rig.host.record()
        rig.camera.happen(.interrupted(.otherApp))
        await until("the card") { rig.host.cut != nil }
        await rig.host.copied()
        #expect(rig.host.message?.title != title, "under the card")
        rig.camera.happen(.interruptionEnded)
        await until("free") { rig.host.resumeBlock == nil }
        rig.host.dismissCut()
        #expect(rig.host.message?.title == title)

        rig.outside.holdsCopies = true
        await rig.host.record()
        await rig.host.toggleRecording()
        await until("closed") { rig.host.message?.title.hasPrefix("Video salvato, in") == true }
        rig.host.scene(isActive: false, isBackground: true)
        await until("off") { !rig.host.isOpen }
        rig.outside.holdsCopies = false
        await rig.host.copied()
        #expect(rig.host.message?.title != title, "in the background")
        rig.host.scene(isActive: true, isBackground: false)
        await until("on return") { rig.host.message?.title == title }
    }

    @Test("«Video salvato» waits for the scanner that opens at the stop, and is said when it closes")
    func savedWaitsForTheScanner() async throws {
        let rig = try await opened()
        await rig.host.record()
        // As a QR expired while recording does: the model opens it the moment
        // the recording is over.
        let model = rig.model
        withObservationTracking {
            _ = model.isCameraRecording
        } onChange: {
            MainActor.assumeIsolated { model.isScannerOpen = true }
        }
        await rig.host.toggleRecording()
        await until("the scanner") { rig.model.isScannerOpen }
        rig.host.scanner(isShown: true)
        await until("the camera makes room") { !rig.host.isOpen }
        #expect(rig.host.message == nil, "nobody would read it")
        rig.model.closeScanner()
        rig.host.scanner(isShown: false)
        await until("said") { rig.host.message?.title.hasPrefix("Video salvato") == true }
    }

    @Test("a long gallery copy holds neither the camera nor the queue")
    func longCopy() async throws {
        let rig = try await opened()
        rig.outside.holdsCopies = true
        await rig.host.record()
        rig.model.isEveningMode = true
        await until("closed") { !rig.host.isOpen && rig.store.forRegia.first?.state == .finished }
        // What the scanner and the background wake wait for.
        let settled = Task { await rig.host.settled() }
        await until("the camera is free") { rig.host.controller?.state == .off }
        rig.model.isEveningMode = false
        await until("open again") { rig.host.controller?.state == .ready }
        #expect(rig.outside.copies.isEmpty, "still being made")
        rig.outside.holdsCopies = false
        await settled.value
        await rig.host.copied()
        #expect(rig.outside.copies.count == 1)
    }

    @Test("the engine is told how the screen is turned, and the controller gets the LUT library")
    func previewAndLibrary() async throws {
        let library = try LUTLibrary(
            root: FileManager.default.temporaryDirectory.appendingPathComponent("lut-\(UUID().uuidString)"))
        let rig = try rig(library: library)
        rig.host.screen(ScreenPlace(orientation: .landscapeLeft))
        rig.host.scene(isActive: true, isBackground: false)
        await rig.host.settled()
        #expect(rig.camera.preview.rotation == 180, "turned before the camera was there")
        rig.host.screen(ScreenPlace(orientation: .landscapeRight))
        #expect(rig.camera.preview.rotation == 0)
        let controller = try #require(rig.host.controller)
        let table = try #require(BuiltInLUT.allCases.first?.table)
        let saved = try await controller.saveLUT(table, named: "Palazzetto", origin: .imported)
        #expect(library.all.contains { $0.id == saved.id })
    }

    @Test("the model knows when the camera records")
    func modelIsTold() async throws {
        let rig = try await opened()
        await rig.host.record()
        #expect(rig.model.isCameraRecording)
        await rig.host.toggleRecording()
        await until("told") { !rig.model.isCameraRecording }
    }

    @Test("another format lets the locked focus go: its square goes too")
    func focusMark() async throws {
        let rig = try await opened()
        await rig.host.toggleFocusLock()
        #expect(rig.host.focusMark != nil && rig.host.controller?.isFocusLocked == true)
        await rig.host.controller?.focus(at: nil, locked: false)
        await until("gone") { rig.host.focusMark == nil }
    }

    @Test("movies kept only for a missing copy: counted, and freed only when the operator says so")
    func waitingForCopy() async throws {
        let outside = Outside()
        outside[.photos] = .denied
        let rig = try await opened(outside)
        var ids: [UUID] = []
        for (delivered, copy) in [(true, StoredRecording.GalleryCopy.failed), (true, .wanted), (false, .failed)] {
            let item = try rig.store.begin(at: Date(), galleryCopy: true)
            try Data([1]).write(to: rig.store.movieURL(item.id))
            try rig.store.finish(item.id)
            try rig.store.setGallery(item.id, copy)
            if delivered { try rig.store.markDelivered(item.id) }
            ids.append(item.id)
        }
        rig.host.save(to: .noCopy)
        #expect(Set(rig.host.waitingForCopy) == Set(ids.prefix(2)))
        #expect(ids.allSatisfy(rig.store.hasMovie), "nothing goes by itself")
        await rig.host.freeWaitingForCopy([ids[0]])
        #expect(!rig.store.hasMovie(ids[0]) && rig.store.hasMovie(ids[1]) && rig.store.hasMovie(ids[2]))
        #expect(rig.host.waitingForCopy == [ids[1]], "only those of the question")
    }

    @Test("a call: the card, true to the file; «Chiudi» takes it away")
    func call() async throws {
        let rig = try await opened()
        await rig.host.record()
        rig.camera.happen(.interrupted(.phoneCall))
        await until("the card") { rig.host.cut != nil }
        #expect(rig.host.cut?.cause == .phoneCall && rig.host.cut?.files == 1)
        rig.camera.happen(.interruptionEnded)
        await until("«Riprendi» works") { rig.host.resumeBlock == nil }
        rig.host.dismissCut()
        #expect(rig.host.cut == nil && rig.host.controller?.state == .ready)
        // «Riprendi» on a second one: a new file.
        await rig.host.record()
        rig.camera.happen(.interrupted(.otherApp))
        await until("again") { rig.host.cut != nil }
        rig.camera.happen(.interruptionEnded)
        await until("free") { rig.host.resumeBlock == nil }
        await rig.host.record()
        #expect(rig.host.controller?.state == .recording && rig.host.cut == nil)
        #expect(rig.store.forRegia.count == 3)
        await rig.host.toggleRecording()
    }

    @Test("the camera does not come back after a cut recording: the card stays and says what to do")
    func brokenAfterCut() async throws {
        let rig = try await opened()
        await rig.host.record()
        rig.host.scene(isActive: false, isBackground: true)
        await rig.host.settled()
        rig.host.scene(isActive: true, isBackground: false)
        await rig.host.settled()
        rig.camera.failing = NSError(domain: "AVFoundationErrorDomain", code: -11819)
        rig.camera.happen(.sessionFailed([]))
        await until("failed") { rig.host.controller?.isUnavailable == true }
        #expect(rig.host.cut?.files == 1 && !rig.host.canRecord)
        #expect(rig.host.resumeBlock?.contains("Riprova") == true)
        #expect(rig.host.cameraFailure?.code == "AVFoundation -11819")
        rig.host.dismissCut()
        rig.camera.failing = nil
        rig.host.reopen()
        await until("open again") { rig.host.controller?.state == .ready }
        #expect(rig.host.cut == nil && rig.host.canRecord && rig.host.cameraFailure == nil)
    }

    @Test("the microphone fails: the picture comes back without it, it is said, and at the next opening it is there")
    func withoutMicrophone() async throws {
        let rig = try await opened()
        #expect(rig.host.hasMicrophone)
        rig.camera.happen(.sessionFailed([], isMicrophone: true))
        await until("without it") { rig.host.controller?.state == .ready && !rig.host.hasMicrophone }
        #expect(rig.host.notice?.title == "Video senza audio")
        #expect(rig.host.notice?.detail?.contains("non si è acceso") == true, "the permission is there")
        rig.host.scene(isActive: false, isBackground: true)
        await rig.host.settled()
        rig.host.scene(isActive: true, isBackground: false)
        await rig.host.settled()
        #expect(rig.host.controller?.state == .ready && rig.host.hasMicrophone)
    }

    @Test("in a phone call: the picture without the sound, and it is said; after the call the sound is back")
    func inACall() async throws {
        let rig = try await opened()
        let calls = rig.host.parts.calls
        calls.set(true)
        rig.camera.happen(.sessionFailed([ErrorCause(domain: NSOSStatusErrorDomain, code: 561_017_449, text: "")]))
        await until("without it") { rig.host.controller?.state == .ready && !rig.host.hasMicrophone }
        #expect(rig.host.notice?.title == "Telefonata in corso: senza audio")
        #expect(rig.host.canRecord && rig.host.cameraFailure == nil)
        await rig.host.record()
        #expect(rig.host.notice?.detail == "Il video che registri è muto.")
        calls.set(false)
        #expect(rig.host.notice?.detail == "L'audio torna quando fermi questo video.")
        await rig.host.toggleRecording()
        await until("the sound") { rig.host.hasMicrophone }
        #expect(rig.host.controller?.state == .ready)
    }

    @Test("the app's own part of the camera cannot be made: the reason is on the page and in the file")
    func noEngine() async throws {
        struct NoMetal: Error {}
        let works = OSAllocatedUnfairLock(initialState: false)
        let store = try RecordingStore(
            root: FileManager.default.temporaryDirectory.appendingPathComponent("host-\(UUID().uuidString)"))
        let host = CameraHost(
            model: Fixture.cameraReady.makeModel(),
            parts: CameraParts(
                makeDriver: {
                    guard works.withLock({ $0 }) else { throw NoMetal() }
                    return FixtureCamera(now: { Date() })
                }, store: store, saveCopy: { _ in true },
                permissions: CameraPermissions(answer: { _ in .granted }, ask: { _ in }),
                memory: InMemoryKeyValueStore(), freeSpace: { 200_000_000_000 }, battery: { nil }, isInFront: { true }, engineSeconds: 0.05))
        host.scene(isActive: true, isBackground: false)
        await host.settled()
        #expect(host.failure == .noEngine)
        #expect(host.cameraFailure?.stage == .engine && host.cameraFailure?.code.contains("NoMetal") == true)
        let file = store.root.appendingPathComponent("camera-failures.json")
        #expect(try String(contentsOf: file, encoding: .utf8).contains("NoMetal"))
        works.withLock { $0 = true }
        await until("made by itself, a moment later") { host.controller?.state == .ready }
        #expect(host.cameraFailure == nil)
    }

    @Test("leaving the app while recording: the file is closed, and it is said on the way back")
    func background() async throws {
        let rig = try await opened()
        await rig.host.record()
        rig.host.scene(isActive: false, isBackground: true)
        await rig.host.settled()
        #expect(rig.store.forRegia.map(\.state) == [.finished])
        #expect(rig.outside.copies.count == 1)
        rig.host.scene(isActive: true, isBackground: false)
        await rig.host.settled()
        #expect(rig.host.controller?.state == .ready)
        #expect(rig.host.cut?.cause == .background)
        #expect(rig.host.canRecord)
    }

    @Test("heat: sending waits while the camera works, and never after")
    func heat() async throws {
        let rig = try await opened()
        rig.camera.happen(.pressure(.serious))
        await until("paused") { rig.model.isSendingPausedForHeat }
        #expect(rig.host.notice?.title == "Telefono caldo: invio in pausa")
        rig.camera.happen(.pressure(.normal))
        await until("resumed") { !rig.model.isSendingPausedForHeat }
        rig.camera.happen(.pressure(.serious))
        await until("paused again") { rig.model.isSendingPausedForHeat }
        rig.model.isEveningMode = true
        await until("the camera closed") { !rig.host.isOpen && !rig.model.isSendingPausedForHeat }
    }

    @Test("battery: once at 20 %, once at 10 %, never on charge")
    func battery() async throws {
        let rig = try await opened()
        #expect(rig.host.batteryNotice == nil)
        rig.outside.battery.percent = 20
        await rig.host.beat()
        #expect(rig.host.batteryNotice?.title == "Batteria al 20 %")
        rig.outside.battery.percent = 19
        await rig.host.beat()
        #expect(rig.host.batteryNotice?.title == "Batteria al 20 %", "not again")
        rig.outside.battery.percent = 10
        await rig.host.beat()
        #expect(rig.host.batteryNotice?.title == "Batteria al 10 %")

        let charging = Outside()
        charging.battery = BatteryReading(percent: 5, isCharging: true)
        let other = try await opened(charging)
        await other.host.beat()
        #expect(other.host.batteryNotice == nil)
    }

    // MARK: - Choices

    @Test("a lens without the wanted rate: said, and the wanted rate comes back")
    func rates() async throws {
        let rig = try await opened()
        await rig.host.change { $0.wantedFPS = 120 }
        await until("stabilization off") { rig.host.message?.title == "A 120 fps la stabilizzazione è spenta" }
        await rig.host.select(lens: "tele")
        await until("60 with the 5x") { rig.host.message?.detail == "Il 5x arriva a 60 fps. Con 1x torna 120." }
        #expect(rig.host.controller?.active?.fps == 60)
        await rig.host.select(lens: "wide")
        #expect(rig.host.controller?.active?.fps == 120)
        await rig.host.record()
        await rig.host.select(lens: "tele")
        #expect(rig.host.message?.title == "5x non disponibile adesso")
        #expect(rig.host.controller?.lensID == "wide")
        await rig.host.toggleRecording()
    }

    @Test("the choices are there at the next launch")
    func memory() async throws {
        let memory = InMemoryKeyValueStore()
        let first = try rig(memory: memory)
        await first.host.prepare()
        await first.host.change { $0.resolution = .hd1080 }
        first.host.controller?.setTarget(.noCopy)
        let second = try rig(memory: memory)
        await second.host.prepare()
        #expect(second.host.controller?.book.current.resolution == .hd1080)
        #expect(second.host.controller?.galleryCopy == false)
    }
}

@Suite("Camera words and places")
struct CameraWordsTests {
    private let good = CameraNotice(tone: .good, title: "Fatto")

    @Test("one notice at a time, the most important")
    func priority() {
        var all = CameraNotice.Inputs(
            startFailed: true, isSessionInterrupted: true, isTooHotForRate: true, fps: 120, isPausedForHeat: true,
            isRecording: false, space: .stop, message: good, battery: CameraNotice(tone: .bad, title: "Batteria"),
            hasAudio: false)
        var seen: [String?] = []
        func note() { seen.append(CameraNotice.current(all)?.title) }
        note()
        all.startFailed = false
        note()
        all.message = nil
        note()
        all.isSessionInterrupted = false
        note()
        all.isTooHotForRate = false
        note()
        all.space = .warning(minutes: 6)
        note()
        all.isPausedForHeat = false
        note()
        all.space = .enough
        note()
        all.battery = nil
        note()
        all.hasAudio = true
        note()
        #expect(
            seen == [
                "Fatto", "Fatto", "Fotocamera occupata", "Telefono troppo caldo",
                "Spazio finito", "Telefono caldo: invio in pausa", "Restano circa 6 minuti", "Batteria",
                "Video senza audio", nil,
            ])
    }

    @Test("a start that failed is said, unless something keeps «Registra» off")
    func startFailed() {
        var inputs = CameraNotice.Inputs(startFailed: true)
        #expect(CameraNotice.current(inputs)?.title == "La registrazione non è partita")
        inputs.space = .stop
        #expect(CameraNotice.current(inputs)?.title == "Spazio finito")
        inputs.space = .enough
        inputs.isTooHotForRate = true
        #expect(CameraNotice.current(inputs)?.title == "Telefono troppo caldo")
    }

    @Test("hot phone: safe, and never «in invio»")
    func hotWords() {
        let on = ConnectionStatus.connected(label: "CAM1", eventName: "Mestre")
        let closed = ClosedRecording(seconds: 83, files: 1, cause: .heat)
        #expect(
            CameraWords.cutText(closed, connection: on, isHot: true)
                == "Il video di 01:23 è salvo ed è in coda: parte quando il telefono si raffredda.")
        let saved = CameraWords.saved(closed, connection: on, isHot: true, copy: true)
        #expect(saved.title == "Video salvato, in coda")
        #expect(saved.detail == "Parte quando il telefono si raffredda · copia in galleria")
    }

    @Test("regia not in use: no word about it, whatever happened to the recording")
    func regiaOff() {
        let one = ClosedRecording(seconds: 83, files: 1, cause: .phoneCall)
        #expect(CameraWords.cutText(one, connection: .off) == "Il video di 01:23 è salvo e va in galleria.")
        #expect(CameraWords.cutText(one, connection: .off, copy: false) == "Il video di 01:23 è salvo e resta nell'app.")
        let saved = CameraWords.saved(ClosedRecording(seconds: 83, files: 1), connection: .off, copy: true)
        #expect(saved.tone == .good && saved.title == "Video salvato" && saved.detail == "01:23 · va in galleria")
        var all: [String] = []
        for files in 0...2 {
            for problem in [nil, ClosedRecording.Problem.empty, .damaged] {
                for copy in [true, false] {
                    let closed = ClosedRecording(seconds: 83, files: files, cause: .heat, problem: problem)
                    all.append(CameraWords.cutText(closed, connection: .off, isHot: true, copy: copy))
                    all.append(CameraWords.saved(closed, connection: .off, isHot: true, copy: copy).spoken)
                }
            }
        }
        for hasPhotos in [true, false] {
            all.append(CameraWords.copyFailed(isSent: false, hasPhotos: hasPhotos).spoken)
        }
        all.append(CameraWords.noPhotos(isSent: false).spoken)
        for text in all {
            #expect(!text.lowercased().contains("regia") && !text.contains("coda") && !text.contains("invi"), "\(text)")
        }
    }

    @Test("the card never promises a video that is not there")
    func cut() {
        let on = ConnectionStatus.connected(label: "CAM1", eventName: "Mestre")
        #expect(
            CameraWords.cutText(ClosedRecording(seconds: 83, files: 1, cause: .phoneCall), connection: on)
                == "Il video di 01:23 è salvo ed è in invio alla regia.")
        #expect(
            CameraWords.cutText(ClosedRecording(seconds: 83, files: 1, cause: .phoneCall), connection: .unreachable)
                == "Il video di 01:23 è salvo ed è in coda: parte quando la regia è collegata.")
        for problem in [ClosedRecording.Problem.empty, .damaged] {
            let text = CameraWords.cutText(
                ClosedRecording(seconds: 0, files: 0, cause: .heat, problem: problem), connection: on)
            #expect(!text.contains("salvo") && !text.contains("in invio"))
            let stopped = CameraWords.saved(
                ClosedRecording(seconds: 0, files: 0, problem: problem), connection: on, copy: true)
            #expect(stopped.tone == .bad && stopped.title == "Nessun video salvato")
        }
        #expect(
            CameraWords.cutText(ClosedRecording(seconds: 3723, files: 2, cause: .heat, problem: .damaged), connection: on)
                .contains("Un pezzo non si può leggere"))
    }

    @Test("numbers as the Italian screens write them")
    func numbers() {
        #expect([0.5, 1, 1.44, 2, 5].map(CameraWords.lens) == ["0,5x", "1x", "1,4x", "2x", "5x"])
        #expect([1, 42, 99, 100, 200].map(CameraWords.minutes) == ["1 min", "42 min", "99 min", "1 h 40", "3 h 20"])
        #expect(CameraWords.timer(84.9) == "01:24")
        #expect(CameraWords.timer(3_661) == "1:01:01")
    }

    @Test("a point of the sensor is drawn where it was touched", arguments: [0, 90, 180, 270])
    func focusSquare(rotation: Int) throws {
        let size = rotation % 180 == 90 ? CGSize(width: 90, height: 160) : CGSize(width: 160, height: 90)
        let geometry = PreviewGeometry(frame: PreviewGeometry.sensor, view: size, rotation: rotation)
        let touch = CGPoint(x: 20, y: 70)
        let back = PreviewGeometry.viewPoint(of: try #require(geometry.sensorPoint(at: touch)), in: size, rotation: rotation)
        #expect(abs(back.x - touch.x) < 0.01 && abs(back.y - touch.y) < 0.01)
    }

    @Test(
        "the picture is whole and nothing is outside the screen",
        arguments: [
            // iPhone 17, 16e, 17 Pro Max, SE.
            (CGSize(width: 402, height: 874), EdgeInsets(top: 62, leading: 0, bottom: 34, trailing: 0)),
            (CGSize(width: 390, height: 844), EdgeInsets(top: 47, leading: 0, bottom: 34, trailing: 0)),
            (CGSize(width: 440, height: 956), EdgeInsets(top: 62, leading: 0, bottom: 34, trailing: 0)),
            (CGSize(width: 375, height: 667), EdgeInsets(top: 20, leading: 0, bottom: 0, trailing: 0)),
        ])
    func layout(size: CGSize, insets: EdgeInsets) {
        let screen = CGRect(origin: .zero, size: size)
        let portrait = CameraLayout(size: size, insets: insets, orientation: .portrait)
        #expect(abs(portrait.video.width / portrait.video.height - 9.0 / 16) < 0.001)
        #expect(screen.contains(portrait.video) && screen.contains(portrait.controls))
        #expect(portrait.video.minY >= insets.top)
        // Alone on the screen: whole, touching two sides, never smaller; the
        // same place when it cannot grow.
        func clean(_ layout: CameraLayout, _ screen: CGRect) {
            let video = layout.cleanVideo
            let ratio = layout.isLandscape ? 16.0 / 9 : 9.0 / 16
            #expect(abs(video.width / video.height - ratio) < 0.001)
            #expect(screen.contains(video.insetBy(dx: 0.01, dy: 0.01)))
            #expect(abs(video.width - screen.width) < 1 || abs(video.height - screen.height) < 1)
            #expect(video.width > layout.video.width - 0.01)
            if insets.top > 20 { #expect(video == layout.video) }
        }
        clean(portrait, screen)
        #expect(portrait.controls.maxY == size.height && portrait.controls.height >= CameraLayout.band)
        #expect(portrait.isBandOverPicture == (insets.top <= 20), "only a small phone has no room under the picture")
        #expect(portrait.overlay.maxY <= portrait.controls.minY + 0.01, "nothing of the picture lies under the buttons")
        #expect(portrait.sheet().minY > portrait.topBar.maxY && portrait.sheet().maxY == size.height)
        #expect(abs(portrait.sheet().height / size.height - 0.75) < 0.01 && portrait.sheet() == portrait.sheet(wide: true))

        let side = insets.top > 20 ? insets.top : 0
        let wide = CGSize(width: size.height, height: size.width)
        let lying = EdgeInsets(top: 0, leading: side, bottom: 20, trailing: side)
        let right = CameraLayout(size: wide, insets: lying, orientation: .landscapeRight)
        let left = CameraLayout(size: wide, insets: lying, orientation: .landscapeLeft)
        for layout in [right, left] {
            #expect(abs(layout.video.width / layout.video.height - 16.0 / 9) < 0.001)
            #expect(CGRect(origin: .zero, size: wide).contains(layout.video.insetBy(dx: 0.01, dy: 0.01)))
            #expect(layout.controls.width >= CameraLayout.recordSide + 8)
            clean(layout, CGRect(origin: .zero, size: wide))
            #expect(!layout.controls.insetBy(dx: 0.01, dy: 0).intersects(layout.video))
            #expect(!layout.isBandOverPicture)
            #expect(!layout.page.insetBy(dx: 0.01, dy: 0).intersects(layout.controls))
            for wide in [false, true] {
                let sheet = layout.sheet(wide: wide)
                #expect(sheet.contains(layout.controls.insetBy(dx: 0.01, dy: 0.01)), "it comes from the side of the thumb")
                #expect(CGRect(origin: .zero, size: layout.size).contains(sheet))
            }
        }
        // The island is on the left in landscapeRight: the button opposite.
        #expect(right.controls.minX > right.video.midX && left.controls.maxX < left.video.midX)
    }

    @Test("the way the sensor is turned for each way of the screen")
    @MainActor
    func rotation() {
        #expect(
            [UIInterfaceOrientation.portrait, .landscapeRight, .landscapeLeft].map(ScreenOrientation.rotation)
                == [90, 0, 180])
    }
}
