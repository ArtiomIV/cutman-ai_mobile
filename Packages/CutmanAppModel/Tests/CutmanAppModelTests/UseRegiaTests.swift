import CutmanProtocol
import CutmanTransfer
import Foundation
import Testing

@testable import CutmanAppModel

/// «Usa la regia»: off, the phone is a camera.
@MainActor
@Suite("Usa la regia", .serialized, .timeLimit(.minutes(1)))
struct UseRegiaTests {
    private let fast = LoopTiming(
        reload: .milliseconds(20), run: .milliseconds(20), check: .milliseconds(20), retry: .milliseconds(20))

    private func settle() async throws { try await Task.sleep(for: .milliseconds(150)) }

    private func recording(_ id: String) -> NewTransfer {
        NewTransfer(
            recordingID: "cam1-" + id, assetID: "cam:" + id, originalName: "CUT_\(id).MOV", creationDate: Date(),
            expectedSize: 10, automatic: true)
    }

    private func filmed(_ id: String) -> NewTransfer {
        NewTransfer(
            recordingID: "pk1-" + id, assetID: id, originalName: id, creationDate: Date(), expectedSize: 10,
            automatic: true)
    }

    /// Every call the regia got, and how many times its session was made.
    private func model(_ h: Harness, _ camera: FakeCamera = FakeCamera([]), log: EventLog = EventLog()) -> AppModel {
        var deps = h.dependencies()
        deps.camera = camera
        let make = deps.makeRuntime
        deps.makeRuntime = { record in
            log.add("runtime")
            let made = try make(record)
            let regia = made.regia
            return PairedRuntime(regia: CountedRegia(inner: regia, log: log), engine: made.engine)
        }
        deps.unpairAtRegia = { _, _ in
            log.add("unpair")
            return .failure(.transport(.cannotConnectToHost))
        }
        deps.probeHosts = { _ in
            log.add("probe")
            return nil
        }
        return AppModel(dependencies: deps)
    }

    private struct CountedRegia: RegiaStatusSource {
        let inner: any RegiaStatusSource
        let log: EventLog
        func me() async throws(MobileAPIError) -> MeOut {
            log.add("me")
            return try await inner.me()
        }
        func cancelUpload(uploadID: String) async throws(MobileAPIError) -> UploadCancelled {
            log.add("cancel")
            return try await inner.cancelUpload(uploadID: uploadID)
        }
        func unpair() async throws(MobileAPIError) -> Unpaired { try await inner.unpair() }
        func close() async { await inner.close() }
        func detachStore() async { await inner.detachStore() }
    }

    // MARK: - The first choice

    @Test("never chosen: off on a phone never paired, on when it is paired, and kept after «Scollega»")
    func byDefault() async throws {
        let fresh = try Harness()
        let first = model(fresh)
        #expect(!first.usesRegia && first.connection == .off)
        await first.start(loop: false)
        #expect(!first.usesRegia && first.connection == .off)
        #expect(fresh.prefs.usesRegia == nil, "nobody has chosen yet")
        #expect(first.selectedTab == .connection, "the switch is there")
        await first.setUsesRegia(true)
        await first.setUsesRegia(false)
        #expect(model(fresh).selectedTab == .camera, "chosen: it opens as a camera")

        let paired = try Harness()
        try paired.savePairing()
        let second = model(paired)
        #expect(second.usesRegia)
        await second.start(loop: false)
        await second.unpair()
        #expect(second.usesRegia && second.connection == .notPaired)
        #expect(model(paired).usesRegia, "it was paired once: the next launch does not change it")
    }

    @Test("the Keychain cannot be read at the first launch: nothing is decided until it can", arguments: [true, false])
    func lockedKeychain(isPaired: Bool) async throws {
        let secrets = FlakySecrets()
        let h = try Harness(secrets: secrets)
        if isPaired { try h.savePairing() }
        secrets.failReads = true
        let model = model(h)
        await model.start(loop: false)
        #expect(model.usesRegia && model.connection == .checking)
        #expect(h.prefs.usesRegia == nil)
        secrets.failReads = false
        await model.refresh()
        #expect(model.usesRegia == isPaired)
        #expect(isPaired ? model.connection == .connected(label: "CAM2", eventName: "Mestre 19/12") : model.connection == .off)
    }

    @Test("a QR accepted turns it on")
    func pairingTurnsItOn() async throws {
        let h = try Harness()
        let model = model(h)
        await model.start(loop: false)
        #expect(!model.usesRegia)
        #expect(await model.pairing.onAccepted?(Harness.record()) == true)
        #expect(model.usesRegia && h.prefs.usesRegia == true)
        #expect(model.connection == .connected(label: "CAM2", eventName: "Mestre 19/12"))
    }

    // MARK: - Off

    @Test("off: the queue and the session end, and nothing more is asked of anybody")
    func nothingOnTheNetwork() async throws {
        let h = try Harness()
        try h.savePairing()
        let log = EventLog()
        let model = model(h, log: log)
        await model.start(loop: true, timing: fast)
        defer { model.stop() }
        try await settle()
        #expect(log.all.contains("me"))
        await model.setUsesRegia(false)
        #expect(model.connection == .off && !model.usesRegia)
        #expect(h.regia.closed)
        #expect(await h.engine.calls.contains("shutdown"))
        #expect(model.record != nil, "still paired")
        let asked = log.all
        let engineCalls = await h.engine.calls
        try await settle()
        model.networkChanged()
        model.setActive(false)
        await model.backgroundWake()
        model.setActive(true)
        await model.refresh()
        try await settle()
        #expect(log.all == asked)
        #expect(await h.engine.calls.count == engineCalls.count)
        #expect(model.connection == .off)
    }

    @Test("an answer already on its way does not bring the regia back")
    func lateAnswer() async throws {
        let h = try Harness()
        try h.savePairing()
        let model = model(h)
        await model.start(loop: false)
        let gate = TestGate()
        h.regia.set(meGate: gate)
        let check = Task { await model.checkRegia() }
        while await !gate.reached { try await Task.sleep(for: .milliseconds(5)) }
        await model.setUsesRegia(false)
        await gate.open()
        await check.value
        #expect(model.connection == .off)
    }

    @Test("launched with it off: the queue never starts; what iOS still carried is stopped")
    func offAtLaunch() async throws {
        let h = try Harness()
        try h.savePairing()
        h.prefs.usesRegia = false
        let log = EventLog()
        let model = model(h, log: log)
        #expect(model.connection == .off)
        await model.start(loop: false)
        #expect(await h.engine.calls == ["shutdown"])
        #expect(h.regia.closed && log.all == ["runtime"])
        #expect(model.connection == .off && model.selectedTab == .camera)
    }

    @Test("unpairings still to tell the regia wait too")
    func unpairingsWait() async throws {
        let h = try Harness()
        try h.savePairing()
        _ = try DeviceKeyStore.loadOrCreate(in: h.secrets)
        h.regia.set(unpair: .failure(.transport(.cannotConnectToHost)))
        let log = EventLog()
        let model = model(h, log: log)
        await model.start(loop: false)
        await model.unpair()
        await model.setUsesRegia(false)
        let before = log.all
        await model.retryUnpairings(force: true)
        #expect(log.all == before)
        #expect(model.pendingUnpairings.count == 1, "kept for when it is turned on")
    }

    // MARK: - The queue

    @Test("the queue waits, is said, and goes on when it is turned on")
    func queueWaits() async throws {
        let h = try Harness()
        try h.savePairing()
        _ = try await h.seeds.sending(confirmed: 1)
        _ = try await h.seeds.stopped(.regiaUnreachable)
        let model = model(h)
        await model.start(loop: false)
        await model.setUsesRegia(false)
        let said = "2 video in coda aspettano: ripartono quando la riaccendi."
        #expect(model.toast.current?.text == "Regia non in uso. \(said)")
        #expect(model.regiaDetail.hasSuffix(said))
        #expect(model.rows.map(\.statusText) == ["In coda", "In coda"])
        #expect(model.summary.text == "2 in coda" && model.eveningLine.text == "2 video in coda")
        #expect(try await h.seeds.store.items().allSatisfy { $0.state != .cancelled }, "nothing is lost")
        await model.setUsesRegia(true)
        #expect(await h.engine.calls.filter { $0 == "start" }.count == 2)
        #expect(model.connection == .connected(label: "CAM2", eventName: "Mestre 19/12"))
        #expect(model.toast.current?.text == "Regia in uso: i 2 video in coda ripartono.")
        #expect(model.summary.text != "2 in coda")
    }

    @Test("empty queue: nothing to say about it")
    func emptyQueue() async throws {
        let h = try Harness()
        try h.savePairing()
        let model = model(h)
        await model.start(loop: false)
        await model.setUsesRegia(false)
        #expect(model.toast.current?.text == "Regia non in uso.")
    }

    @Test("«Riprova» with it off: refused, and why")
    func retryRefused() async throws {
        let h = try Harness()
        try h.savePairing()
        let item = try await h.seeds.stopped(.phoneSpaceLow)
        let model = model(h)
        await model.start(loop: false)
        await model.setUsesRegia(false)
        await model.perform(.retry, on: item.id)
        #expect(model.toast.current?.text == "Accendi prima «Usa la regia», nella scheda Connessione.")
        #expect(await !h.engine.calls.contains("retry"))
    }

    @Test("touched twice in one breath: the last one decides", arguments: [true, false])
    func quickly(endsOn: Bool) async throws {
        let h = try Harness()
        try h.savePairing()
        let model = model(h)
        await model.start(loop: false)
        if !endsOn {
            await model.setUsesRegia(false)
        }
        async let first: Void = model.setUsesRegia(!endsOn)
        async let second: Void = model.setUsesRegia(endsOn)
        _ = await (first, second)
        await model.regiaChange?.value
        #expect(model.usesRegia == h.prefs.usesRegia)
        #expect((model.runtime != nil) == model.usesRegia)
        #expect((model.connection == .off) == !model.usesRegia)
    }

    // MARK: - «Invio automatico»

    @Test("off turns «Invio automatico» off; on does not turn it on again; filmed meanwhile = never queued")
    func autoSend() async throws {
        let h = try Harness()
        try h.savePairing()
        let model = model(h)
        await model.start(loop: false)
        await model.setAutoSend(true)
        try await Task.sleep(for: .milliseconds(20))
        // Filmed while it was on; the watcher did not bring it yet.
        h.videos.save(filmed("A"))
        try await Task.sleep(for: .milliseconds(20))
        await model.setUsesRegia(false)
        #expect(model.autoSendSince == nil)
        #expect(model.items.map(\.originalName) == ["A"])
        #expect(model.autoSendDetail == "Per usarlo accendi «Usa la regia», nella scheda Connessione.")
        await model.setAutoSend(true)
        #expect(model.autoSendSince == nil && model.toast.current?.kind == .refused)
        try await Task.sleep(for: .milliseconds(20))
        h.videos.save(filmed("B"))
        await model.setUsesRegia(true)
        #expect(model.autoSendSince == nil)
        await model.catchUpRecordings()
        try await Task.sleep(for: .milliseconds(20))
        await model.setAutoSend(true)
        await model.catchUpRecordings()
        #expect(model.items.map(\.originalName) == ["A"])
    }

    // MARK: - Recordings of the camera

    @Test("recorded while it is off: never queued later, not even after a relaunch; before it, yes")
    func recordedWhileOff() async throws {
        let h = try Harness()
        try h.savePairing()
        let camera = FakeCamera([])
        let first = model(h, camera)
        await first.start(loop: false)
        await first.setAutoSend(true)
        try await Task.sleep(for: .milliseconds(20))
        // Closed while it was on, not queued yet.
        camera.add(recording("before"))
        await first.setUsesRegia(false)
        #expect(first.items.map(\.recordingID) == ["cam1-before"])
        camera.add(recording("off"))
        #expect(await first.queueCameraRecordings() == 0)
        #expect(first.isLeftOut(recordingID: "cam1-off") && !first.isLeftOut(recordingID: "cam1-before"))
        await first.setUsesRegia(true)
        await first.catchUpRecordings()
        #expect(first.items.map(\.recordingID) == ["cam1-before"])

        // A crash while recording with it off: found by the next launch.
        await first.setUsesRegia(false)
        first.stop()
        camera.add(recording("crash"))
        let second = model(h, camera)
        await second.start(loop: false)
        await second.setUsesRegia(true)
        await second.setAutoSend(true)
        try await Task.sleep(for: .milliseconds(20))
        camera.add(recording("on"))
        await second.catchUpRecordings()
        #expect(Set(second.items.map(\.recordingID)) == ["cam1-before", "cam1-on"])
        // Only the ones left out are offered back to the gallery.
        #expect(Set(camera.log) == ["removed cam1-off false", "removed cam1-crash false"])
    }

    @Test("its gallery copy picked by hand is queued, on or off")
    func pickedByHand() async throws {
        let h = try Harness()
        try h.savePairing()
        h.prefs.dismissedRecordings = ["pk1-X"]
        h.videos.add("X", name: "CUT_1.MOV")
        let model = model(h)
        await model.start(loop: false)
        await model.setUsesRegia(false)
        await model.addPicked(["X"])
        #expect(model.items.map(\.recordingID) == ["pk1-X"])
        #expect(model.toast.current?.text == "1 video in coda: parte quando accendi «Usa la regia»")
    }
}
