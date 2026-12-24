import CryptoKit
import CutmanProtocol
import CutmanTransfer
import Foundation
import Testing

@testable import CutmanAppModel

/// The device keys pairing and the runtime read, in order.
final class KeyLog: @unchecked Sendable {
    // @unchecked: every field is touched only under `lock`.
    private let lock = NSLock()
    private var pairingKeys: [String] = []
    private var runtimeKeys: [String] = []

    func pairing(_ key: String) { lock.withLock { pairingKeys.append(key) } }
    func runtime(_ key: String) { lock.withLock { runtimeKeys.append(key) } }
    var pairing: [String] { lock.withLock { pairingKeys } }
    var runtime: [String] { lock.withLock { runtimeKeys } }
}

/// The stored device key, made (in software, as on the simulator) when
/// there is none: the tests never depend on the Secure Enclave, which
/// refuses keys while the Mac has no user logged in.
func storedSoftwareKey(in store: any SecretStore) throws -> any DeviceKey {
    if try store.data(for: DeviceKeyStore.storageKey) == nil {
        // Kind byte 2 = software raw key (DeviceKeyStore's format).
        try store.set(Data([2]) + P256.Signing.PrivateKey().rawRepresentation, for: DeviceKeyStore.storageKey)
    }
    return try DeviceKeyStore.load(from: store)
}

/// The fixes of the T16.15 review: pairing again, the old runtime's end,
/// the loops, «Togli» and «Scollega», the addresses, the revoked phone.
@MainActor
@Suite("App model: pairing again, removal, loops", .serialized, .timeLimit(.minutes(1)))
struct AppModelReviewTests {
    private func waitUntil(_ condition: @MainActor () async -> Bool) async throws {
        for _ in 0..<300 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("condition never became true")
    }

    // MARK: 1. Scollega, then pairing again

    @Test("Scollega then pairing again: pairing and session use the SAME new key (no «Non più collegato»)")
    func repairAfterUnpairUsesOneKey() async throws {
        let h = try Harness()
        let keys = KeyLog()
        let secrets = h.secrets
        let service = try Harness.accepting()
        var deps = h.dependencies()
        deps.makePairingService = {
            keys.pairing(try storedSoftwareKey(in: secrets).publicKeyBase64)
            return service
        }
        let engine = h.engine
        let regia = h.regia
        deps.makeRuntime = { _ in
            keys.runtime(try DeviceKeyStore.load(from: secrets).publicKeyBase64)
            return PairedRuntime(regia: regia, engine: engine)
        }
        let model = AppModel(dependencies: deps)
        await model.start(loop: false)
        model.scanned(inviteURI())
        await model.pairing.settle()
        #expect(model.connection == .connected(label: "CAM2", eventName: "Mestre 19/12"))

        await model.unpair()
        #expect(try secrets.data(for: DeviceKeyStore.storageKey) == nil, "the key went with the pairing")

        model.openScanner()
        model.scanned(inviteURI(code: String(repeating: "C", count: 21) + "A"))
        await model.pairing.settle()
        #expect(model.pairing.phase == .accepted(regiaName: "PC di regia", label: "CAM2"))
        #expect(keys.pairing.count == 2, "a pairing service made for each QR")
        #expect(keys.pairing.last == keys.runtime.last, "the session signs with the key the regia was given")
        #expect(keys.pairing.first != keys.pairing.last, "a new key after Scollega")
        #expect(model.connection == .connected(label: "CAM2", eventName: "Mestre 19/12"))
    }

    @Test("the live runtime never creates a key, and keeps its session token in its pairing's own slot")
    func liveWiring() throws {
        let secrets = InMemorySecretStore()
        let seeds = try Seeds()
        let deps = AppDependencies.live(
            secrets: secrets, store: seeds.store,
            staging: StagingArea(root: FileManager.default.temporaryDirectory.appendingPathComponent("lw-\(UUID())")),
            videos: FakeVideos(), preferences: AppPreferences(store: InMemoryKeyValueStore()),
            device: DeviceDescription(name: "iPhone", osVersion: "26", appVersion: "0.1"))
        let record = Harness.record()
        #expect(throws: DeviceKeyError.missing) { try deps.makeRuntime(record) }
        #expect(secrets.keys.isEmpty, "no key created by the runtime")
        _ = try storedSoftwareKey(in: secrets)
        let runtime = try deps.makeRuntime(record)
        let session = try #require(runtime.regia as? SessionClient)
        #expect(session.tokenKey == record.sessionTokenKey)
        #expect(session.tokenKey != SessionClient.tokenStorageKey)
        #expect(
            record.sessionTokenKey != Harness.record(pin: String(repeating: "Q", count: 43)).sessionTokenKey,
            "another regia, another slot")
    }

    // MARK: 2. The old runtime ends before the new one starts

    @Test("scanning the same regia again: the old queue and session end BEFORE the new ones start")
    func repairShutsDownTheOldRuntime() async throws {
        let h = try Harness()
        try h.savePairing()
        let log = EventLog()
        let made = EventLog()
        let store = h.seeds.store
        let staging = h.staging
        var deps = h.dependencies(pairing: try Harness.accepting())
        deps.makeRuntime = { _ in
            let n = made.all.count + 1
            made.add("\(n)")
            return PairedRuntime(
                regia: FakeRegia(.success(Harness.me), name: "R\(n)", log: log),
                engine: FakeEngine(store: store, staging: staging, name: "E\(n)", log: log))
        }
        let model = AppModel(dependencies: deps)
        await model.start(loop: false)
        model.scanned(inviteURI())
        await model.pairing.settle()
        let order = log.all
        let shutdown = try #require(order.firstIndex(of: "E1.shutdown"))
        let closed = try #require(order.firstIndex(of: "R1.close"))
        let started = try #require(order.firstIndex(of: "E2.start"))
        #expect(shutdown < started && closed < started, "\(order)")
        #expect(!order[shutdown...].dropFirst().contains { $0.hasPrefix("E1.") }, "the old queue is asked nothing more")
        #expect(!order[closed...].contains("R1.me"), "the old regia is asked nothing more")
    }

    // MARK: 5. The loops never freeze the list

    @Test("a slow preparation never freezes the list: items reload while runOnce works")
    func loopsDoNotFreeze() async throws {
        let h = try Harness()
        try h.savePairing()
        let gate = TestGate()
        await h.engine.set(runGate: gate)
        let model = h.model()
        await model.start(
            loop: true,
            timing: LoopTiming(reload: .milliseconds(20), run: .milliseconds(30), check: .seconds(60), retry: .seconds(60)))
        defer { model.stop() }
        try await waitUntil { await gate.reached }
        // While runOnce is still «preparing», a new item appears in the store.
        let added = try await h.seeds.preparing("IMG_LENTO.MOV")
        // (Seeded in two writes, «in coda» then «preparo»: the list shows both in turn.)
        try await waitUntil { model.rows.first { $0.id == added.id }?.statusText == "Preparo la copia da inviare…" }
        let runs = await h.engine.calls.filter { $0 == "runOnce" }.count
        #expect(runs == 1, "runOnce never overlaps itself")
        await gate.open()
    }

    @Test("in the foreground the retry loop also follows the uploads «in invio» nothing follows")
    func foregroundSafetyNet() async throws {
        let h = try Harness()
        try h.savePairing()
        let model = h.model()
        await model.start(
            loop: true,
            timing: LoopTiming(reload: .seconds(60), run: .seconds(60), check: .seconds(60), retry: .milliseconds(20)))
        defer { model.stop() }
        try await waitUntil { await h.engine.calls.contains("followIdleSending") }
        let calls = await h.engine.calls
        let retry = try #require(calls.firstIndex(of: "retryWaiting"))
        let follow = try #require(calls.firstIndex(of: "followIdleSending"))
        #expect(retry < follow, "\(calls)")
    }

    @Test("a background launch (T16.13): no loop acts until the app comes to the foreground, then they all do")
    func backgroundLaunchWaitsForTheForeground() async throws {
        let h = try Harness()
        try h.savePairing()
        let model = h.model()
        model.setActive(false)
        await model.start(
            loop: true,
            timing: LoopTiming(reload: .milliseconds(20), run: .milliseconds(20), check: .seconds(60), retry: .seconds(60)))
        defer { model.stop() }
        try await Task.sleep(for: .milliseconds(200))
        let before = await h.engine.calls
        #expect(!before.contains("runOnce"), "the queue is not run in the background: \(before)")
        #expect(before.contains("start"), "the queue itself is open, for the session's events: \(before)")
        model.setActive(true)
        try await waitUntil { await h.engine.calls.contains("runOnce") }
        #expect(await h.engine.calls.contains("foreground"), "coming to the foreground resumes the queue")
    }

    // MARK: 6. Togli on a row being sent

    @Test("Togli on a video half sent: asks first, «Tolgo…», then cancelled on the regia")
    func removeAsksForOpenUpload() async throws {
        let h = try Harness()
        try h.savePairing()
        let sending = try await h.seeds.sending(confirmed: 17)
        let model = h.model()
        await model.start(loop: false)
        await h.engine.set(cancelRegia: .cancelled)
        await model.requestRemove(sending.id)
        let question = try #require(model.pendingRemoval)
        #expect(question.text.hasPrefix("Il video è a metà invio ("))
        #expect(question.text.hasSuffix("). Toglierlo?"))
        #expect(model.items.count == 1, "nothing removed before the answer")
        model.pendingRemoval = nil  // the dialog closes before its action's task runs
        await model.confirmRemoval(question.id)
        #expect(model.pendingRemoval == nil)
        #expect(model.items.isEmpty)
        #expect(await h.engine.calls.contains("cancel"))
        #expect(model.toast.current?.text == "Tolto dalla lista: il video resta in galleria.")
    }

    @Test("Togli on a video never opened on the regia: no question")
    func removeWithoutUploadDoesNotAsk() async throws {
        let h = try Harness()
        let queued = try await h.seeds.queued()
        let model = h.model()
        await model.start(loop: false)
        await model.requestRemove(queued.id)
        #expect(model.pendingRemoval == nil)
        #expect(model.items.isEmpty)
    }

    @Test("Togli of a video the regia had already: «Era già arrivato in regia: tolto solo dalla lista»")
    func removeAlreadyDelivered() async throws {
        let h = try Harness()
        try h.savePairing()
        let sending = try await h.seeds.sending(confirmed: 1)
        let model = h.model()
        await model.start(loop: false)
        await h.engine.set(cancelRegia: .alreadyDelivered)
        await model.perform(.remove, on: sending.id)
        #expect(model.toast.current?.text == "Era già arrivato in regia: tolto solo dalla lista.")
        #expect(model.items.isEmpty)
    }

    @Test("Togli with the regia unreachable: removed here, the cancel kept and sent when the regia answers")
    func removeNotReachedIsSentLater() async throws {
        let h = try Harness()
        try h.savePairing()
        let sending = try await h.seeds.sending(confirmed: 1)
        let uploadID = try #require(sending.uploadID)
        let model = h.model(me: .failure(.transport(.timedOut)))
        await model.start(loop: false)
        await h.engine.set(cancelRegia: .notReached(uploadID: uploadID))
        await model.perform(.remove, on: sending.id)
        #expect(model.items.isEmpty)
        #expect(model.toast.current?.text == "Tolto dalla lista. La regia non risponde: glielo dico appena torna raggiungibile.")
        #expect(h.prefs.pendingCancels.map(\.uploadID) == [uploadID])
        #expect(h.prefs.pendingCancels.first?.registration == Harness.record().sessionTokenKey)

        // Still unreachable: kept.
        await model.refresh()
        #expect(h.regia.cancelCalls.isEmpty)
        // The regia answers, but the upload's evening is closed (404): kept.
        h.regia.set(me: .success(Harness.me))
        h.regia.set(cancelError: .api(APIError(httpStatus: 404, code: .uploadNotFound, message: "x")), for: uploadID)
        await model.refresh()
        #expect(h.regia.cancelCalls == [uploadID])
        #expect(h.prefs.pendingCancels.count == 1)
        // Asked again at once: not sent again (at most once a minute).
        h.regia.set(cancelError: nil, for: uploadID)
        await model.refresh()
        #expect(h.regia.cancelCalls == [uploadID], "at most once a minute")
    }

    @Test("a pending cancel is sent at the first answer of its own regia, then dropped")
    func pendingCancelFlushed() async throws {
        let h = try Harness()
        try h.savePairing()
        let mine = PendingCancel(uploadID: "U-mine", registration: Harness.record().sessionTokenKey, since: Date())
        let other = PendingCancel(uploadID: "U-other", registration: "session-token.other", since: Date())
        let old = PendingCancel(
            uploadID: "U-old", registration: Harness.record().sessionTokenKey, since: Date().addingTimeInterval(-15 * 86400))
        h.prefs.pendingCancels = [mine, other, old]
        let model = h.model()
        await model.start(loop: false)
        #expect(h.regia.cancelCalls == ["U-mine"], "only this pairing's, never another regia's, never a stale one")
        #expect(h.prefs.pendingCancels == [other])
    }

    // MARK: 7. Invio automatico

    @Test("Scollega: «Invio automatico» never brings the removed videos back")
    func unpairDismissesRecordings() async throws {
        let h = try Harness()
        try h.savePairing()
        h.videos.add("a", name: "IMG_1.MOV")
        let model = h.model()
        await model.start(loop: false)
        await model.setAutoSend(true)
        await model.addPicked(["a"])
        #expect(model.items.count == 1)
        await model.unpair()
        #expect(h.prefs.dismissedRecordings.contains("pk1-a"))
        // The watcher, started again, sees the recording once more.
        let again = try #require(h.videos.transfer(forLocalIdentifier: "a", automatic: true))
        h.videos.record(again)
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.items.isEmpty)
    }

    @Test("at launch with «Invio automatico» on, a video already in the queue is not announced again")
    func noLaunchToastSpam() async throws {
        let h = try Harness()
        h.prefs.oldQueueCleanup = OldQueueCleanup(found: 0, isDone: true)
        h.leaveAutoSendOn(since: Date().addingTimeInterval(-3600))
        let existing = NewTransfer(
            recordingID: "pk1-old", assetID: "old", originalName: "IMG_OLD.MOV", creationDate: Date(), expectedSize: 10,
            automatic: true)
        _ = try await h.seeds.store.enqueue(existing)
        let model = h.model()
        await model.start(loop: false)
        #expect(model.items.count == 1, "the list was read before the watcher started")
        h.videos.record(existing)
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.toast.current == nil, "no «Nuovo video in coda» for a video already there")
        #expect(await h.engine.calls.contains("enqueue") == false)
    }

    // MARK: 8. Scollega

    @Test("Scollega wipes the phone FIRST, then tells the regia (DELETE /me); the screen never waits")
    func unpairWipesFirst() async throws {
        let h = try Harness()
        try h.savePairing()
        _ = try storedSoftwareKey(in: h.secrets)
        _ = try await h.seeds.sending(confirmed: 1)
        let secrets = h.secrets
        let seenAtUnpair = EventLog()
        let model = h.model()
        h.regia.onUnpair = {
            let record = PairingRecordStore(store: secrets).load()
            let key = try? secrets.data(for: DeviceKeyStore.storageKey)
            seenAtUnpair.add(record == nil && key == nil ? "wiped" : "still-there")
        }
        await model.start(loop: false)
        await model.unpair()
        #expect(seenAtUnpair.all == ["wiped"], "nothing of the pairing left when the regia is told")
        #expect(h.regia.detached, "the session kept its token in memory only")
        #expect(h.regia.unpairCalls == 1)
        #expect(h.regia.cancelCalls.isEmpty)
        #expect(!model.isUnpairing)
        #expect(model.toast.current?.kind == .done)
    }

    @Test("Scollega that cannot delete the key says so, never «Telefono scollegato»")
    func unpairReportsLocalFailure() async throws {
        let flaky = FlakySecrets()
        let h = try Harness(secrets: flaky)
        try h.savePairing()
        _ = try storedSoftwareKey(in: flaky)
        flaky.failDeletes([DeviceKeyStore.storageKey])
        let model = h.model()
        await model.start(loop: false)
        await model.unpair()
        #expect(model.toast.current?.kind == .refused)
        #expect(model.toast.current?.text.contains("la chiave del telefono") == true)
        #expect(model.toast.current?.text.contains("«Scollega»") == false, "no «Scollega» left to press")
        #expect(model.toast.current?.text.contains("non verrà riusata") == true)
        #expect(model.record == nil)
        #expect(h.prefs.retiredDeviceKey != nil)
    }

    @Test("a key Scollega could not delete is never paired again: deleted first, or the pairing refused")
    func retiredKeyNeverReused() async throws {
        let flaky = FlakySecrets()
        let h = try Harness(secrets: flaky)
        try h.savePairing()
        _ = try storedSoftwareKey(in: flaky)
        flaky.failDeletes([DeviceKeyStore.storageKey])
        let model = h.model(pairing: try Harness.accepting(deviceID: "NEW"))
        await model.start(loop: false)
        await model.unpair()
        // The Keychain still refuses: the pairing stops, the old key unused.
        model.openScanner()
        model.scanned(inviteURI())
        await model.pairing.settle()
        guard case .failed(let message) = model.pairing.phase else {
            Issue.record("phase \(model.pairing.phase)")
            return
        }
        #expect(message == PairingFailure.oldKeyKept.message)
        #expect(model.record == nil)
        // It deletes now: the old key goes before the new pairing.
        flaky.failDeletes([])
        model.openScanner()
        model.scanned(inviteURI())
        await model.pairing.settle()
        #expect(model.record?.deviceID == "NEW")
        #expect(try flaky.data(for: DeviceKeyStore.storageKey) == nil, "the retired key is gone")
        #expect(h.prefs.retiredDeviceKey == nil)
    }

    @Test("the key could be neither read nor deleted: «some key, kept», the next pairing refused all the same")
    func retiredKeyUnknown() async throws {
        let flaky = FlakySecrets()
        let h = try Harness(secrets: flaky)
        try h.savePairing()
        _ = try storedSoftwareKey(in: flaky)
        let model = h.model(pairing: try Harness.accepting(deviceID: "NEW"))
        await model.start(loop: false)
        flaky.failDeletes([DeviceKeyStore.storageKey])
        flaky.failReads = true
        await model.unpair()
        flaky.failReads = false
        #expect(h.prefs.retiredDeviceKey == RetiredDeviceKey.unknown)
        model.openScanner()
        model.scanned(inviteURI())
        await model.pairing.settle()
        #expect(model.pairing.phase == .failed(PairingFailure.oldKeyKept.message), "never reused on a guess")
        #expect(model.record == nil)
        // Deletable now: whatever key is stored goes, then the new pairing.
        flaky.failDeletes([])
        model.openScanner()
        model.scanned(inviteURI())
        await model.pairing.settle()
        #expect(model.record?.deviceID == "NEW")
        #expect(h.prefs.retiredDeviceKey == nil)
    }

    @Test("the toast when the saved pairing stayed: restart, it comes back, Scollega again")
    func wipeLeftRecordMessage() {
        let text = AppModel.wipeLeftMessage([AppModel.recordLeft], videosLeft: 0)
        #expect(text.contains("Riavvia l'app") && text.contains("«Scollega»"))
        let videos = AppModel.wipeLeftMessage(["2 video della lista"], videosLeft: 2)
        #expect(videos.contains("«Togli»") && !videos.contains("«Scollega»"))
    }

    // MARK: 9. Pairing feedback

    @Test("accepted but the record cannot be saved: no «Collegato», the old pairing untouched")
    func saveFailureIsNotConnected() async throws {
        let flaky = FlakySecrets()
        let h = try Harness(secrets: flaky)
        try h.savePairing(deviceID: "OLD")
        let model = h.model(pairing: try Harness.accepting(deviceID: "NEW"))
        await model.start(loop: false)
        flaky.failSets([PairingRecordStore.storageKey])
        model.scanned(inviteURI())
        await model.pairing.settle()
        guard case .failed(let message) = model.pairing.phase else {
            Issue.record("phase \(model.pairing.phase)")
            return
        }
        #expect(message.contains("non ha potuto salvare"))
        #expect(model.record?.deviceID == "OLD")
        #expect(await h.engine.calls.contains("shutdown") == false, "the old runtime keeps working")
    }

    @Test("Annulla once the regia accepted: refused, no «annullato» toast, the pairing completes")
    func cancelWhileFinishing() async throws {
        let h = try Harness()
        let model = h.model(pairing: try Harness.accepting())
        await model.start(loop: false)
        let gate = TestGate()
        let original = model.pairing.onAccepted
        model.pairing.onAccepted = { record in
            await gate.wait()
            return await original?(record) ?? false
        }
        model.scanned(inviteURI())
        try await waitUntil { await gate.reached }
        #expect(model.pairing.isFinishing)
        model.cancelPairing()
        #expect(model.toast.current?.text != "Collegamento annullato.")
        await gate.open()
        await model.pairing.settle()
        #expect(model.pairing.phase == .accepted(regiaName: "PC di regia", label: "CAM2"))
        #expect(model.toast.current?.text == "Collegato a PC di regia.")
    }

    // MARK: 10. A late /me of the old regia

    @Test("a /me answer that arrives after Scollega changes nothing")
    func staleMeIgnored() async throws {
        let h = try Harness()
        try h.savePairing()
        let model = h.model()
        await model.start(loop: false)
        let gate = TestGate()
        h.regia.set(me: .success(MeOut(
            deviceID: "DEV1", deviceName: "iPhone", label: "CAM9", assigned: true,
            event: EventRef(eventID: "ev-old", name: "Vecchia"))))
        h.regia.set(meGate: gate)
        let late = Task { await model.refresh() }
        try await waitUntil { await gate.reached }
        await model.unpair()
        await gate.open()
        await late.value
        #expect(model.connection == .notPaired)
        #expect(model.eventNames["ev-old"] == nil, "the old regia's answer is not remembered")
    }

    // MARK: 11. Addresses

    @Test("the current address stops answering: the other saved addresses are tried, the session moves")
    func failover() async throws {
        let h = try Harness()
        try PairingRecordStore(store: h.secrets).save(
            PairingRecord(
                deviceID: "DEV1", hosts: ["10.0.0.1", "10.0.0.9"], port: 8711, spkiPin: String(repeating: "A", count: 43),
                regiaName: "PC di regia", pairedAt: Date()))
        let opened = EventLog()
        var deps = h.dependencies(me: .failure(.transport(.timedOut)))
        let engine = h.engine
        let regia = h.regia
        deps.makeRuntime = { record in
            opened.add(record.hosts.first ?? "-")
            return PairedRuntime(regia: regia, engine: engine)
        }
        deps.probeHosts = { _ in "10.0.0.9" }
        let model = AppModel(dependencies: deps)
        await model.start(loop: false)
        await model.refresh()
        #expect(opened.all == ["10.0.0.1"], "not before \(AppModel.failoverAfter) checks without an answer")
        await model.refresh()
        #expect(opened.all == ["10.0.0.1", "10.0.0.9"])
        #expect(model.record?.hosts == ["10.0.0.9", "10.0.0.1"])
        #expect(PairingRecordStore(store: h.secrets).load()?.hosts.first == "10.0.0.9")
        #expect(await h.engine.calls.contains("shutdown"))
    }

    @Test("another regia's key at the current address (a hotspot on the same IP): pairing kept, other addresses tried")
    func anotherKeyAtTheAddress() async throws {
        let h = try Harness()
        try PairingRecordStore(store: h.secrets).save(
            PairingRecord(
                deviceID: "DEV1", hosts: ["192.168.137.1", "10.0.0.9"], port: 8711,
                spkiPin: String(repeating: "A", count: 43), regiaName: "PC di regia", pairedAt: Date()))
        _ = try storedSoftwareKey(in: h.secrets)
        let opened = EventLog()
        var deps = h.dependencies(me: .failure(.serverIdentityMismatch))
        let engine = h.engine
        let regia = h.regia
        deps.makeRuntime = { record in
            opened.add(record.hosts.first ?? "-")
            return PairedRuntime(regia: regia, engine: engine)
        }
        deps.probeHosts = { _ in "10.0.0.9" }
        let model = AppModel(dependencies: deps)
        await model.start(loop: false)
        #expect(model.connection == .identityChanged)
        #expect(model.record != nil, "never forgotten for another key")
        await model.refresh()
        await model.refresh()
        #expect(opened.all == ["192.168.137.1", "10.0.0.9"], "the pinned regia's other address is tried")
        #expect(PairingRecordStore(store: h.secrets).load() != nil)
    }

    // MARK: 12. Smaller items

    @Test("device_revoked: the pairing is forgotten, the phone says to scan a new QR")
    func revokedForgetsPairing() async throws {
        for code in [APIErrorCode.deviceRevoked, .deviceUnknown] {
            let h = try Harness()
            try h.savePairing()
            _ = try storedSoftwareKey(in: h.secrets)
            try h.secrets.set("t", for: Harness.record().sessionTokenKey)
            let model = h.model(me: .failure(.api(APIError(httpStatus: 401, code: code, message: "x"))))
            await model.start(loop: false)
            #expect(model.record == nil)
            #expect(model.connection == .pairingLost)
            #expect(h.memorySecrets.keys.isEmpty, "record, key and session gone")
            #expect(model.toast.current?.text.contains("inquadra un QR nuovo") == true)
            #expect(h.regia.closed)
            await model.refresh()
            #expect(model.connection == .pairingLost, "the explanation stays until a new QR")
        }
    }

    @Test("signature_invalid is not a revocation: the pairing is kept")
    func signatureInvalidKeepsPairing() async throws {
        let h = try Harness()
        try h.savePairing()
        let model = h.model(me: .failure(.api(APIError(httpStatus: 401, code: .signatureInvalid, message: "x"))))
        await model.start(loop: false)
        #expect(model.record != nil)
        #expect(model.connection == .pairingLost)
    }

    @Test("Keychain not readable at launch: «checking», not «not paired»; read again later")
    func keychainLockedAtLaunch() async throws {
        let flaky = FlakySecrets()
        let h = try Harness(secrets: flaky)
        try h.savePairing()
        flaky.failReads = true
        let model = h.model()
        #expect(model.connection == .checking)
        #expect(model.selectedTab == .camera)
        await model.start(loop: false)
        #expect(model.connection == .checking)
        #expect(model.record == nil)
        flaky.failReads = false
        await model.refresh()
        #expect(model.record?.deviceID == "DEV1")
        #expect(model.connection == .connected(label: "CAM2", eventName: "Mestre 19/12"))
    }

    @Test("first scan ever, no answer: the «Rete locale» permission is named; later, the usual sentence")
    func localNetworkHint() async throws {
        let h = try Harness()
        let model = h.model(pairing: ScriptedPairing(start: .failure(.unreachable), statuses: []))
        await model.start(loop: false)
        model.scanned(inviteURI())
        await model.pairing.settle()
        #expect(model.pairing.phase == .failed(PairingFailure.localNetworkMessage))
        h.prefs.regiaReached = true
        model.openScanner()
        model.scanned(inviteURI(code: String(repeating: "D", count: 21) + "A"))
        await model.pairing.settle()
        #expect(model.pairing.phase == .failed(PairingFailure.unreachable.message))
    }
}
