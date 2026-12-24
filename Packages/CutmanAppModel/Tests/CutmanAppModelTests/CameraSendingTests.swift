import CutmanProtocol
import CutmanTransfer
import Foundation
import Testing

@testable import CutmanAppModel

/// «Invio automatico» is one switch for the gallery and for the app's camera:
/// what counts is the instant a recording was started (T16.32).
@MainActor
@Suite("Invio automatico: the app's camera", .serialized, .timeLimit(.minutes(1)))
struct CameraSendingTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// A phone with its camera, its library, its clock and what survives a relaunch.
    @MainActor
    private struct Phone {
        var h: Harness
        let clock: TestClock
        let camera = FakeCamera([])

        init(paired: Bool = true, at start: Date, access: LibraryAccess = .full) throws {
            h = try Harness(access: access)
            let clock = TestClock(start)
            self.clock = clock
            h.now = { clock.now }
            if paired { try h.savePairing() }
            h.prefs.usesRegia = true
        }

        func launch() async -> AppModel {
            var deps = h.dependencies()
            deps.camera = camera
            let model = AppModel(dependencies: deps)
            await model.start(loop: false)
            return model
        }

        /// «Registra»: the file is not closed yet.
        func begin(_ id: String, _ model: AppModel) -> NewTransfer {
            model.cameraStarts(at: clock.now)
            return file(id)
        }

        /// A file the camera opens now.
        func file(_ id: String) -> NewTransfer {
            clock.advance(0.3)
            return NewTransfer(
                recordingID: "cam1-" + id, assetID: "cam:" + id, originalName: "CUT_\(id).MOV", creationDate: clock.now,
                expectedSize: 10, automatic: true)
        }

        /// The file is closed, as the camera's screen says it.
        func end(_ recording: NewTransfer, _ model: AppModel) async {
            clock.advance(60)
            camera.add(recording)
            await model.queueCameraRecordings()
        }

        /// Filmed with the iPhone's Camera, now.
        func film(_ id: String) {
            let new = NewTransfer(
                recordingID: "pk1-" + id, assetID: id, originalName: "IMG_\(id).MOV", creationDate: clock.now,
                expectedSize: 10, automatic: true)
            h.videos.save(new)
            h.videos.record(new)
            clock.advance(60)
        }

        func turn(_ on: Bool, _ model: AppModel) async {
            clock.advance(1)
            await model.setAutoSend(on)
            clock.advance(1)
        }

        func queue() async throws -> Set<String> {
            Set(try await h.seeds.store.items().filter { $0.state != .cancelled }.map(\.recordingID))
        }
    }

    private func evening(_ id: String) -> Result<MeOut, MobileAPIError> {
        .success(
            MeOut(
                deviceID: "DEV1", deviceName: "iPhone", label: "CAM2", assigned: true,
                event: EventRef(eventID: id, name: "Serata \(id)")))
    }

    private func settle() async throws { try await Task.sleep(for: .milliseconds(120)) }

    /// Everything that looks again for videos to queue.
    private func wakeUp(_ phone: Phone) async throws -> AppModel {
        let model = await phone.launch()
        await model.catchUpRecordings()
        model.setActive(false)
        await model.backgroundWake()
        model.setActive(true)
        try await settle()
        return model
    }

    // MARK: - On, off, on

    @Test("off: neither goes; on: both; off and on again: only the new ones; nor after a relaunch, a wake, a late gallery copy")
    func onOffOn() async throws {
        let phone = try Phone(at: start)
        let model = await phone.launch()
        #expect(!model.sendsCameraVideos)
        await phone.end(phone.begin("before", model), model)
        phone.film("before")
        #expect(try await phone.queue().isEmpty)

        await phone.turn(true, model)
        #expect(model.sendsCameraVideos)
        await phone.end(phone.begin("A", model), model)
        phone.film("A")
        try await settle()
        await phone.turn(false, model)
        #expect(model.toast.current?.text == "Invio automatico spento. Finisco i 2 video già in coda.")
        #expect(!model.sendsCameraVideos)
        await phone.end(phone.begin("off", model), model)
        #expect(!model.isLastTakeSent && model.isLeftOut(recordingID: "cam1-off"))
        phone.film("off")
        await phone.turn(true, model)
        await phone.end(phone.begin("B", model), model)
        phone.film("B")
        try await settle()
        let expected: Set = ["cam1-A", "pk1-A", "cam1-B", "pk1-B"]
        #expect(try await phone.queue() == expected)
        model.stop()

        let again = try await wakeUp(phone)
        #expect(try await phone.queue() == expected)
        // The app frees its own movie only after asking the camera, which
        // knows whether the gallery has it.
        #expect(phone.camera.log.contains("removed cam1-off false"))
        #expect(!phone.camera.log.contains("removed cam1-A false"))
        again.stop()
    }

    // MARK: - The start counts

    @Test("running when it goes off: it still goes, all its files, also after a crash")
    func offDuringARecording() async throws {
        let phone = try Phone(at: start)
        let model = await phone.launch()
        await phone.turn(true, model)
        let first = phone.begin("first", model)
        await phone.turn(false, model)
        // Its closing window is used up while the recording is still open.
        await model.catchUpRecordings()
        let begun = try #require(first.creationDate)
        #expect(model.isLastTakeSent && model.sendsRecording(startedAt: begun))
        // An interruption cuts the take: the second file begins with the switch off.
        let second = phone.file("second")
        await phone.end(first, model)
        await phone.end(second, model)
        #expect(try await phone.queue() == ["cam1-first", "cam1-second"])

        await phone.turn(true, model)
        let third = phone.begin("crash", model)
        await phone.turn(false, model)
        await model.catchUpRecordings()
        model.stop()
        // Found again by the next launch.
        phone.camera.add(third)
        try await wakeUp(phone).stop()
        #expect(try await phone.queue() == ["cam1-first", "cam1-second", "cam1-crash"])
    }

    @Test("begun while off: it does not go, though it is on before it ends; nor all its files, nor after a crash")
    func onDuringARecording() async throws {
        let phone = try Phone(at: start)
        let model = await phone.launch()
        let first = phone.begin("first", model)
        await phone.turn(true, model)
        #expect(model.sendsCameraVideos && !model.isLastTakeSent)
        let second = phone.file("second")
        await phone.end(first, model)
        await phone.end(second, model)
        #expect(try await phone.queue().isEmpty)
        #expect(model.isLeftOut(recordingID: "cam1-first") && model.isLeftOut(recordingID: "cam1-second"))

        await phone.turn(false, model)
        let third = phone.begin("crash", model)
        await phone.turn(true, model)
        model.stop()
        phone.camera.add(third)
        let again = try await wakeUp(phone)
        #expect(try await phone.queue().isEmpty)
        await phone.end(phone.begin("next", again), again)
        #expect(try await phone.queue() == ["cam1-next"])
    }

    @Test("the regia's evening changes, or 18 hours pass, during a recording: it goes, the next one does not")
    func itsEnd() async throws {
        for isTimeUp in [true, false] {
            let phone = try Phone(at: start)
            let model = await phone.launch()
            await phone.turn(true, model)
            if isTimeUp { phone.clock.advance(AutoSendSession.lifetime - 60) }
            let last = phone.begin("last", model)
            #expect(model.isLastTakeSent)
            phone.clock.advance(120)
            if !isTimeUp {
                phone.h.regia.set(me: evening("ev-20"))
                await model.checkRegia()
            }
            await phone.end(last, model)
            let next = phone.begin("next", model)
            #expect(model.autoSendSince == nil && !model.isLastTakeSent)
            await phone.end(next, model)
            #expect(try await phone.queue() == ["cam1-last"], "\(isTimeUp ? "18 hours" : "another evening")")
        }
    }

    // MARK: - From the version before

    @Test("recordings of the version before: what is in the queue stays; the rest only if the switch was on then")
    func upgrade() async throws {
        let phone = try Phone(at: start)
        let queued = try await phone.h.seeds.camera()
        phone.camera.add(phone.file("off"))
        phone.clock.advance(10)
        phone.h.leaveAutoSendOn(since: phone.clock.now)
        phone.camera.add(phone.file("on"))
        let model = await phone.launch()
        #expect(try await phone.queue() == [queued.recordingID, "cam1-on"])
        #expect(model.isLeftOut(recordingID: "cam1-off"))
    }

    // MARK: - The gallery

    @Test("limited or refused Photos: only the app's recordings go, and it is said", arguments: [LibraryAccess.limited, .denied])
    func withoutTheGallery(access: LibraryAccess) async throws {
        let phone = try Phone(at: start, access: access)
        let model = await phone.launch()
        await phone.turn(true, model)
        #expect(model.autoSendSince != nil && model.toast.current?.kind == .done)
        #expect(
            model.toast.current?.text == "Invio automatico acceso: partono solo i video registrati con l'app da adesso.")
        #expect(model.autoSendDetail.hasPrefix("Fino a fine serata, solo i video nuovi"))
        #expect(model.libraryNotice == .onlyTheApp)
        await phone.end(phone.begin("A", model), model)
        phone.film("A")
        await model.catchUpRecordings()
        #expect(try await phone.queue() == ["cam1-A"])
        await phone.turn(false, model)
        #expect(model.libraryNotice == nil)
        await phone.end(phone.begin("B", model), model)
        #expect(try await phone.queue() == ["cam1-A"])
    }

    @Test("one left out, picked by hand in the gallery: the same recording, once")
    func pickedByHand() async throws {
        let phone = try Phone(at: start)
        let model = await phone.launch()
        await phone.end(phone.begin("A", model), model)
        #expect(try await phone.queue().isEmpty)
        // What the app's library says of the copy (`PhotoVideoSource`).
        phone.h.videos.add("copy", name: "CUT_A.MOV", recordingID: "cam1-A")
        await model.addPicked(["copy"])
        #expect(try await phone.queue() == ["cam1-A"])
        #expect(!model.isLeftOut(recordingID: "cam1-A"))
        await model.catchUpRecordings()
        #expect(model.items.count == 1)
    }

    // MARK: - Without the regia

    @Test("regia not in use: nothing goes, whatever the switch said when it was begun")
    func withoutTheRegia() async throws {
        let phone = try Phone(at: start)
        let model = await phone.launch()
        await phone.turn(true, model)
        let running = phone.begin("running", model)
        await model.setUsesRegia(false)
        #expect(!model.sendsCameraVideos && !model.isLastTakeSent)
        await phone.end(running, model)
        await phone.end(phone.begin("off", model), model)
        await model.setUsesRegia(true)
        #expect(!model.sendsCameraVideos, "the switch does not come back by itself")
        await model.catchUpRecordings()
        #expect(try await phone.queue().isEmpty)
    }

    @Test("a file for the regia: whenever it is in use, whatever the switch; decided when the recording starts")
    func forRegia() async throws {
        let phone = try Phone(at: start)
        let model = await phone.launch()
        defer { model.stop() }
        #expect(model.recordsForRegia && !model.sendsCameraVideos && !model.isLastTakeForRegia)
        _ = phone.begin("off", model)
        #expect(model.isLastTakeForRegia && !model.isLastTakeSent)
        await model.setUsesRegia(false)
        #expect(!model.recordsForRegia && model.isLastTakeForRegia)
        _ = phone.begin("camera", model)
        await model.setUsesRegia(true)
        #expect(model.recordsForRegia && !model.isLastTakeForRegia)

        let unpaired = await (try Phone(paired: false, at: start)).launch()
        defer { unpaired.stop() }
        #expect(!unpaired.recordsForRegia)
        await unpaired.setAutoSend(true)
        #expect(unpaired.recordsForRegia == unpaired.sendsCameraVideos)
    }

    @Test("a take written by the version before: for the regia if it was sent")
    func olderTake() throws {
        let old = Data(#"[{"since":1,"goesByItself":true}]"#.utf8)
        let take = try #require(try JSONDecoder().decode([CameraTake].self, from: old).first)
        #expect(take.isForRegia == nil && take.goesByItself)
    }

    @Test("«a mano»: only with a regia in use, a phone paired to it, and the switch off")
    func byHand() async throws {
        let phone = try Phone(at: start)
        let model = await phone.launch()
        defer { model.stop() }
        #expect(model.sendsByHand)
        await phone.turn(true, model)
        #expect(!model.sendsByHand)
        await phone.turn(false, model)
        #expect(model.sendsByHand)
        await model.setUsesRegia(false)
        #expect(!model.sendsByHand, "nobody expects them there")

        let alone = try Phone(paired: false, at: start)
        let unpaired = await alone.launch()
        defer { unpaired.stop() }
        #expect(!unpaired.sendsByHand)
    }
}
