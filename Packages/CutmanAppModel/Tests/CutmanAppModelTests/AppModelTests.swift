import CutmanProtocol
import CutmanTransfer
import Foundation
import Testing

@testable import CutmanAppModel

/// The library with videos the test names.
final class FakeVideos: VideoSource, @unchecked Sendable {
    // @unchecked: every field is touched only under `lock`.
    private let lock = NSLock()
    private var accessValue: LibraryAccess
    private var afterRequest: LibraryAccess
    private var known: [String: String] = [:]
    private var continuation: AsyncStream<NewTransfer>.Continuation?

    init(access: LibraryAccess = .full, afterRequest: LibraryAccess? = nil) {
        accessValue = access
        self.afterRequest = afterRequest ?? access
    }

    func add(_ id: String, name: String) {
        lock.withLock { known[id] = name }
    }

    func access() -> LibraryAccess { lock.withLock { accessValue } }

    func requestAccess() async -> LibraryAccess {
        lock.withLock {
            accessValue = afterRequest
            return accessValue
        }
    }

    func transfer(forLocalIdentifier id: String, automatic: Bool) -> NewTransfer? {
        guard let name = lock.withLock({ known[id] }) else { return nil }
        return NewTransfer(
            recordingID: "pk1-" + id, assetID: id, originalName: name, creationDate: Date(), expectedSize: 1000,
            automatic: automatic)
    }

    func chunkSource(for item: TransferItem) -> (any ChunkSource)? { nil }

    func newRecordings(since: Date) -> AsyncStream<NewTransfer> {
        let (stream, continuation) = AsyncStream.makeStream(of: NewTransfer.self)
        lock.withLock { self.continuation = continuation }
        return stream
    }

    func record(_ new: NewTransfer) {
        _ = lock.withLock { continuation }?.yield(new)
    }
}

/// The paired queue's engine, recording what it was asked (cancels and
/// enqueues act on the real store, as the coordinator would).
actor FakeEngine: QueueEngine {
    let offline: OfflineEngine
    private(set) var calls: [String] = []

    init(store: TransferStore, staging: StagingArea) {
        offline = OfflineEngine(store: store, staging: staging)
    }

    func start() async { calls.append("start") }
    func foreground() async { calls.append("foreground") }
    func runOnce(source: any VideoSource) async { calls.append("runOnce") }
    func retryWaiting() async { calls.append("retryWaiting") }

    func enqueue(_ new: NewTransfer) async throws -> TransferItem {
        calls.append("enqueue")
        return try await offline.enqueue(new)
    }

    func retry(_ id: UUID) async throws -> TransferItem {
        calls.append("retry")
        return try await offline.store.update(id, event: .retry)
    }

    func resendHere(_ id: UUID) async throws -> TransferItem {
        calls.append("resendHere")
        return try await offline.store.update(id, event: .retry)
    }

    func cancel(_ id: UUID) async throws -> TransferItem {
        calls.append("cancel")
        return try await offline.cancel(id)
    }
}

struct FakeRegia: RegiaStatusSource {
    let result: Result<MeOut, MobileAPIError>

    func me() async throws(MobileAPIError) -> MeOut {
        try result.get()
    }
}

@MainActor
struct Harness {
    let secrets = InMemorySecretStore()
    let seeds: Seeds
    let videos: FakeVideos
    let engine: FakeEngine
    let prefs = AppPreferences(store: InMemoryKeyValueStore())
    let staging: StagingArea

    init(access: LibraryAccess = .full, afterRequest: LibraryAccess? = nil) throws {
        seeds = try Seeds()
        videos = FakeVideos(access: access, afterRequest: afterRequest)
        staging = StagingArea(root: FileManager.default.temporaryDirectory.appendingPathComponent("am-\(UUID())"))
        engine = FakeEngine(store: seeds.store, staging: staging)
    }

    static let event = EventRef(eventID: "ev-19", name: "Mestre 19/12")
    static let me = MeOut(deviceID: "DEV1", deviceName: "iPhone", label: "CAM2", assigned: true, event: event)

    func model(
        pairing: ScriptedPairing? = nil, me: Result<MeOut, MobileAPIError> = .success(Harness.me)
    ) -> AppModel {
        let engine = engine
        let service = pairing ?? ScriptedPairing(start: .failure(.unreachable), statuses: [])
        let deps = AppDependencies(
            secrets: secrets, store: seeds.store, staging: staging, videos: videos, preferences: prefs,
            makePairingService: { service },
            makeRuntime: { _ in PairedRuntime(regia: FakeRegia(result: me), engine: engine, forgetSession: {}) })
        return AppModel(dependencies: deps)
    }

    func savePairing(deviceID: String = "DEV1", pin: String = String(repeating: "A", count: 43)) throws {
        try PairingRecordStore(store: secrets).save(
            PairingRecord(
                deviceID: deviceID, hosts: ["192.168.1.20"], port: 8711, spkiPin: pin, regiaName: "PC di regia",
                pairedAt: Date()))
    }
}

@MainActor
@Suite("App model", .serialized)
struct AppModelTests {
    @Test("never paired: opens on Connessione, «Nessuna regia», nothing runs")
    func notPaired() async throws {
        let h = try Harness()
        let model = h.model()
        #expect(model.selectedTab == .connection)
        await model.start(loop: false)
        #expect(model.connection == .notPaired)
        #expect(await h.engine.calls.isEmpty)
    }

    @Test("paired: opens on Video, the queue starts, /me gives the label")
    func paired() async throws {
        let h = try Harness()
        try h.savePairing()
        let model = h.model()
        #expect(model.selectedTab == .videos)
        #expect(model.connection == .checking)
        await model.start(loop: false)
        #expect(model.connection == .connected(label: "CAM2", eventName: "Mestre 19/12"))
        #expect(model.label == "CAM2")
        #expect(model.eventNames == ["ev-19": "Mestre 19/12"])
        #expect(await h.engine.calls == ["start"])
    }

    @Test("the scanner refuses another app's QR and keeps scanning")
    func scannerRefuses() async throws {
        let h = try Harness()
        let model = h.model()
        model.openScanner()
        model.scanned("https://example.com")
        #expect(model.isScannerOpen)
        #expect(model.scannerMessage == "Questo non è un QR di CutManAI")
        #expect(model.pairing.phase == .idle)
    }

    @Test("a CutManAI QR: scanner closes, pairing accepted, record saved, session opened")
    func scanAndPair() async throws {
        let h = try Harness()
        let sent = PairingRequestSent(
            started: PairingStarted(
                pairingID: Secret("P" + String(repeating: "a", count: 21)), matchCode: "4821", status: .pending,
                expiresAt: Date().addingTimeInterval(120)),
            endpoint: try #require(MobileEndpoint(host: "192.168.1.20", port: 8711)))
        let service = ScriptedPairing(
            start: .success(sent), statuses: [.success(PairingStatusOut(status: .accepted, deviceID: "DEV1", label: "CAM2"))])
        let model = h.model(pairing: service)
        await model.start(loop: false)
        model.openScanner()
        model.scanned(inviteURI())
        #expect(!model.isScannerOpen)
        await model.pairing.settle()
        #expect(model.pairing.phase == .accepted(regiaName: "PC di regia", label: "CAM2"))
        #expect(PairingRecordStore(store: h.secrets).load()?.deviceID == "DEV1")
        #expect(model.record?.regiaName == "PC di regia")
        #expect(model.connection == .connected(label: "CAM2", eventName: "Mestre 19/12"))
        #expect(model.toast.current?.text == "Collegato a PC di regia.")
        #expect(await h.engine.calls.contains("start"))
    }

    @Test("pairing again: same registration keeps the upload tokens, another regia drops them")
    func repairTokens() async throws {
        for (pin, kept) in [(String(repeating: "A", count: 43), true), (String(repeating: "Q", count: 43), false)] {
            let h = try Harness()
            try h.savePairing(pin: pin)
            try h.secrets.set("token", for: "upload-token.U1")
            try h.secrets.set("session", for: SessionClient.tokenStorageKey)
            let sent = PairingRequestSent(
                started: PairingStarted(
                    pairingID: Secret("P" + String(repeating: "a", count: 21)), matchCode: "1111", status: .pending,
                    expiresAt: Date().addingTimeInterval(120)),
                endpoint: try #require(MobileEndpoint(host: "192.168.1.20", port: 8711)))
            let service = ScriptedPairing(
                start: .success(sent), statuses: [.success(PairingStatusOut(status: .accepted, deviceID: "DEV1", label: nil))])
            let model = h.model(pairing: service)
            await model.start(loop: false)
            model.scanned(inviteURI())  // its pin is "A"×43
            await model.pairing.settle()
            #expect(h.secrets.keys.contains("upload-token.U1") == kept)
            #expect(!h.secrets.keys.contains(SessionClient.tokenStorageKey))
        }
    }

    @Test("Scollega: uploads cancelled, tokens, session, key and record gone; delivered stay")
    func unpair() async throws {
        let h = try Harness()
        try h.savePairing()
        try h.secrets.set("token", for: "upload-token.U1")
        try h.secrets.set("session", for: SessionClient.tokenStorageKey)
        try h.secrets.set(Data([1, 2, 3]), for: DeviceKeyStore.storageKey)
        let live = try await h.seeds.sending(confirmed: 1)
        let done = try await h.seeds.delivered()
        let model = h.model()
        await model.start(loop: false)
        #expect(model.liveItemCount == 1)
        await model.unpair()
        #expect(h.secrets.keys.isEmpty, "every secret of the pairing is gone")
        #expect(model.record == nil && model.connection == .notPaired)
        #expect(model.selectedTab == .connection)
        #expect(await h.engine.calls.contains("cancel"))
        #expect(try await h.seeds.store.item(live.id) == nil)
        #expect(try await h.seeds.store.item(done.id)?.state == .delivered)
        #expect(model.items.map(\.id) == [done.id])
        #expect(model.toast.current?.kind == .done)
    }

    @Test("picking: added, already there, unreadable; a refused format stops at once")
    func pick() async throws {
        let h = try Harness()
        h.videos.add("a", name: "IMG_1.MOV")
        h.videos.add("b", name: "IMG_2.MOV")
        h.videos.add("c", name: "foto.HEIC")
        let model = h.model()
        await model.start(loop: false)
        #expect(await model.prepareToPick())
        await model.addPicked(["a", "b", "zz"])
        #expect(model.items.count == 2)
        #expect(model.toast.current?.text == "2 video in coda: partono dopo il collegamento · 1 non si può leggere")
        await model.addPicked(["a"])
        #expect(model.toast.current?.text == "1 era già in lista")
        await model.addPicked(["c"])
        #expect(model.toast.current?.text == "1 non accettato: vedi Trasferimenti")
        #expect(model.toast.current?.kind == .refused)
        let heic = try #require(model.items.first { $0.originalName == "foto.HEIC" })
        #expect(heic.state == .stopped && heic.stopReason == .formatNotAllowed)
    }

    @Test("limited access: a picked video outside the allowed ones says why, and how to fix it")
    func pickOutsideSelection() async throws {
        let h = try Harness(access: .limited)
        h.videos.add("a", name: "IMG_1.MOV")
        let model = h.model()
        await model.start(loop: false)
        #expect(await model.prepareToPick())
        await model.addPicked(["a", "not-allowed"])
        #expect(model.toast.current?.text
            == "1 video in coda: partono dopo il collegamento · 1 non è tra i video consentiti all'app: vedi Video")
        #expect(model.libraryNotice == .outsideSelection)
        #expect(LibraryNotice.outsideSelection.message.contains("Accesso completo"))
        await model.addPicked(["x", "y"])
        #expect(model.toast.current?.text == "2 non sono tra i video consentiti all'app: vedi Video")
        #expect(model.toast.current?.kind == .refused)
    }

    @Test("no library access: the picker does not open, the reason is shown")
    func pickDenied() async throws {
        let h = try Harness(access: .notDetermined, afterRequest: .denied)
        let model = h.model()
        #expect(await model.prepareToPick() == false)
        #expect(model.libraryNotice == .denied)
        #expect(model.toast.current?.kind == .refused)
    }

    @Test("Invio automatico: refused with limited access; on with full access, only new recordings, never a removed one")
    func autoSend() async throws {
        let limited = try Harness(access: .limited)
        let refused = limited.model()
        await refused.setAutoSend(true)
        #expect(refused.autoSendSince == nil && refused.libraryNotice == .needsFullAccess)
        #expect(refused.toast.current?.kind == .refused)

        let h = try Harness(access: .full)
        let model = h.model()
        await model.start(loop: false)
        await model.setAutoSend(true)
        #expect(model.autoSendSince != nil && h.prefs.autoSendSince != nil)
        let new = NewTransfer(
            recordingID: "pk1-new", assetID: "new", originalName: "IMG_9.MOV", creationDate: Date(), expectedSize: 10,
            automatic: true)
        h.videos.record(new)
        for _ in 0..<200 where model.items.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.items.map(\.recordingID) == ["pk1-new"])
        #expect(model.toast.current?.text == "Nuovo video in coda: IMG_9.MOV")

        await model.perform(.remove, on: try #require(model.items.first).id)
        #expect(model.items.isEmpty)
        #expect(h.prefs.dismissedRecordings == ["pk1-new"])
        h.videos.record(new)
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.items.isEmpty, "a removed recording is never queued again by itself")

        await model.setAutoSend(false)
        #expect(model.autoSendSince == nil && h.prefs.autoSendSince == nil)
    }

    @Test("Riprova without a regia says to pair first")
    func retryUnpaired() async throws {
        let h = try Harness()
        let item = try await h.seeds.stopped(.regiaUnreachable)
        let model = h.model()
        await model.start(loop: false)
        await model.perform(.retry, on: item.id)
        #expect(model.toast.current?.text == "Collega prima il telefono alla regia, nella scheda Connessione.")
        #expect(model.toast.current?.kind == .refused)
    }

    @Test("Riprova when paired: the engine is asked, the toast says the outcome")
    func retryPaired() async throws {
        let h = try Harness()
        try h.savePairing()
        let item = try await h.seeds.stopped(.regiaDiskFull)
        let model = h.model()
        await model.start(loop: false)
        await model.perform(.retry, on: item.id)
        #expect(await h.engine.calls.contains("retry"))
        #expect(model.toast.current?.text == "Di nuovo in invio: IMG_0414.MOV")
        #expect(model.busy.isEmpty)
    }

    @Test("connection problems reach the screen")
    func unreachable() async throws {
        let h = try Harness()
        try h.savePairing()
        let model = h.model(me: .failure(.transport(.cannotConnectToHost)))
        await model.start(loop: false)
        #expect(model.connection == .unreachable)
    }
}
