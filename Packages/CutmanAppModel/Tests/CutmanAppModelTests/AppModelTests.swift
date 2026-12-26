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
    private var known: [String: (name: String, recordingID: String)] = [:]
    private var continuation: AsyncStream<NewTransfer>.Continuation?

    init(access: LibraryAccess = .full, afterRequest: LibraryAccess? = nil) {
        accessValue = access
        self.afterRequest = afterRequest ?? access
    }

    /// - Parameter recordingID: a gallery copy of the app's camera has the
    ///   one of its recording.
    func add(_ id: String, name: String, recordingID: String? = nil) {
        lock.withLock { known[id] = (name, recordingID ?? "pk1-" + id) }
    }

    /// Copies of a Log.
    var originals: Set<String> = []
    func isOriginal(localIdentifier id: String) -> Bool { lock.withLock { originals.contains(id) } }

    func access() -> LibraryAccess { lock.withLock { accessValue } }

    func requestAccess() async -> LibraryAccess {
        lock.withLock {
            accessValue = afterRequest
            return accessValue
        }
    }

    func transfer(forLocalIdentifier id: String, automatic: Bool) -> NewTransfer? {
        guard let video = lock.withLock({ known[id] }) else { return nil }
        return NewTransfer(
            recordingID: video.recordingID, assetID: id, originalName: video.name, creationDate: Date(), expectedSize: 1000,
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

    /// The library as a whole look sees it (`recordings(since:)`); returned
    /// WHOLE, older videos included, so the model's own cutoff is tested.
    private var library: [NewTransfer] = []
    private(set) var looks = 0

    /// A video saved to the library while the app was not watching.
    func save(_ new: NewTransfer) {
        lock.withLock { library.append(new) }
    }

    func recordings(since: Date) -> [NewTransfer] {
        lock.withLock {
            looks += 1
            return library
        }
    }
}

/// What happened, in order, across every fake of one test.
final class EventLog: @unchecked Sendable {
    // @unchecked: `entries` is touched only under `lock`.
    private let lock = NSLock()
    private var entries: [String] = []

    func add(_ entry: String) { lock.withLock { entries.append(entry) } }
    var all: [String] { lock.withLock { entries } }
}

/// A gate a fake waits on until the test opens it.
actor TestGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var reached = false

    func wait() async {
        reached = true
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

/// The paired queue's engine, recording what it was asked (cancels and
/// enqueues act on the real store, as the coordinator would).
actor FakeEngine: QueueEngine {
    let offline: OfflineEngine
    let name: String
    let log: EventLog?
    private(set) var calls: [String] = []
    /// The `within` of every `catchUpSending`.
    private(set) var catchUpLimits: [Duration] = []
    /// What the regia «did» on cancel; `nil`: what the offline engine says.
    var cancelRegia: RegiaCancel?
    /// `runOnce` waits for this gate (a slow preparation).
    var runGate: TestGate?
    /// `runOnce` runs until its task is cancelled (a preparation iOS cuts short).
    var runUntilCancelled = false
    func set(runUntilCancelled: Bool) { self.runUntilCancelled = runUntilCancelled }

    init(store: TransferStore, staging: StagingArea, name: String = "E", log: EventLog? = nil) {
        offline = OfflineEngine(store: store, staging: staging)
        self.name = name
        self.log = log
    }

    func set(cancelRegia: RegiaCancel?) { self.cancelRegia = cancelRegia }
    func set(runGate: TestGate?) { self.runGate = runGate }
    /// `cancel` waits for this gate AFTER cancelling (a removal half done).
    var cancelGate: TestGate?
    func set(cancelGate: TestGate?) { self.cancelGate = cancelGate }

    private func note(_ call: String) {
        calls.append(call)
        log?.add("\(name).\(call)")
    }

    func start() async { note("start") }
    func foreground() async { note("foreground") }
    func runOnce(source: any VideoSource) async {
        note("runOnce")
        if let runGate { await runGate.wait() }
        if runUntilCancelled {
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(2)) }
            note("runOnce cancelled")
        }
    }
    func retryWaiting() async { note("retryWaiting") }
    func catchUpSending(within limit: Duration) async {
        catchUpLimits.append(limit)
        note("catchUpSending")
    }
    func followIdleSending() async { note("followIdleSending") }
    func shutdown() async { note("shutdown") }

    func enqueue(_ new: NewTransfer) async throws -> TransferItem {
        note("enqueue")
        if let enqueueGate { await enqueueGate.wait() }
        return try await offline.enqueue(new)
    }

    func retry(_ id: UUID) async throws -> TransferItem {
        note("retry")
        return try await offline.store.update(id, event: .retry)
    }

    func resendHere(_ id: UUID) async throws -> TransferItem {
        note("resendHere")
        return try await offline.store.update(id, event: .retry)
    }

    func cancelOnPhone(_ id: UUID) async throws -> CancelOutcome {
        note("cancelOnPhone")
        return try await offline.cancelOnPhone(id)
    }

    /// `enqueue` waits for this gate BEFORE queueing.
    var enqueueGate: TestGate?
    func set(enqueueGate: TestGate?) { self.enqueueGate = enqueueGate }

    func cancel(_ id: UUID) async throws -> CancelOutcome {
        note("cancel")
        if cancelRegia == .alreadyDelivered {
            let item = try await offline.store.update(id, event: .delivered)
            return CancelOutcome(item: item, regia: .alreadyDelivered)
        }
        let outcome = try await offline.cancel(id)
        if let cancelGate { await cancelGate.wait() }
        return CancelOutcome(item: outcome.item, regia: cancelRegia ?? outcome.regia)
    }
}

/// The paired regia's session: `/me` answers what the test set; cancels
/// are recorded.
final class FakeRegia: RegiaStatusSource, @unchecked Sendable {
    // @unchecked: every field is touched only under `lock`.
    private let lock = NSLock()
    private var meResult: Result<MeOut, MobileAPIError>
    private var cancelErrors: [String: MobileAPIError] = [:]
    private var meGate: TestGate?
    private var unpairResult: Result<Unpaired, MobileAPIError> = .success(
        Unpaired(deviceID: "DEV1", status: .revoked))
    private var unpairs = 0
    private var unpairGate: TestGate?
    private(set) var cancelled: [String] = []
    private(set) var isClosed = false
    private(set) var isDetached = false
    let name: String
    let log: EventLog?
    /// Called at each cancel (the test checks what the phone held then).
    var onCancel: (@Sendable () -> Void)?
    /// Called at each `DELETE /me` (the test checks what the phone held then).
    var onUnpair: (@Sendable () -> Void)?

    init(_ me: Result<MeOut, MobileAPIError>, name: String = "R", log: EventLog? = nil) {
        meResult = me
        self.name = name
        self.log = log
    }

    func set(me: Result<MeOut, MobileAPIError>) { lock.withLock { meResult = me } }
    func set(cancelError: MobileAPIError?, for uploadID: String) { lock.withLock { cancelErrors[uploadID] = cancelError } }
    func set(meGate: TestGate?) { lock.withLock { self.meGate = meGate } }
    func set(unpair: Result<Unpaired, MobileAPIError>) { lock.withLock { unpairResult = unpair } }
    func set(unpairGate: TestGate?) { lock.withLock { self.unpairGate = unpairGate } }
    var cancelCalls: [String] { lock.withLock { cancelled } }
    var unpairCalls: Int { lock.withLock { unpairs } }
    var closed: Bool { lock.withLock { isClosed } }
    var detached: Bool { lock.withLock { isDetached } }

    func me() async throws(MobileAPIError) -> MeOut {
        if let gate = lock.withLock({ meGate }) {
            lock.withLock { meGate = nil }
            await gate.wait()
        }
        log?.add("\(name).me")
        return try lock.withLock { meResult }.get()
    }

    func cancelUpload(uploadID: String) async throws(MobileAPIError) -> UploadCancelled {
        onCancel?()
        log?.add("\(name).cancel")
        let error = lock.withLock {
            cancelled.append(uploadID)
            return cancelErrors[uploadID]
        }
        if let error { throw error }
        return UploadCancelled(uploadID: uploadID, status: .cancelled)
    }

    func unpair() async throws(MobileAPIError) -> Unpaired {
        if let gate = lock.withLock({ unpairGate }) {
            await gate.wait()
        }
        onUnpair?()
        log?.add("\(name).unpair")
        let result = lock.withLock {
            unpairs += 1
            return unpairResult
        }
        return try result.get()
    }

    func close() async {
        lock.withLock { isClosed = true }
        log?.add("\(name).close")
    }

    func detachStore() async {
        lock.withLock { isDetached = true }
        log?.add("\(name).detach")
    }
}

/// A `SecretStore` that fails where the test says.
final class FlakySecrets: SecretStore, @unchecked Sendable {
    // @unchecked: the switches are touched only under `lock`.
    let inner = InMemorySecretStore()
    private let lock = NSLock()
    private var failReadsFlag = false
    private var failDeleteKeys: Set<String> = []
    private var failSetKeys: Set<String> = []

    var failReads: Bool {
        get { lock.withLock { failReadsFlag } }
        set { lock.withLock { failReadsFlag = newValue } }
    }
    func failDeletes(_ keys: Set<String>) { lock.withLock { failDeleteKeys = keys } }
    func failSets(_ keys: Set<String>) { lock.withLock { failSetKeys = keys } }

    func data(for key: String) throws -> Data? {
        if failReads { throw SecretStoreError.keychain(-25308) }  // errSecInteractionNotAllowed
        return try inner.data(for: key)
    }

    func set(_ data: Data, for key: String) throws {
        if lock.withLock({ failSetKeys.contains(key) }) { throw SecretStoreError.keychain(-34018) }
        try inner.set(data, for: key)
    }

    func delete(_ key: String) throws {
        if lock.withLock({ failDeleteKeys.contains(key) }) { throw SecretStoreError.keychain(-34018) }
        try inner.delete(key)
    }

    func keys(withPrefix prefix: String) throws -> [String] {
        try inner.keys(withPrefix: prefix)
    }
}

@MainActor
struct Harness {
    let secrets: any SecretStore
    let seeds: Seeds
    let videos: FakeVideos
    let engine: FakeEngine
    let regia: FakeRegia
    let prefs = AppPreferences(store: InMemoryKeyValueStore())
    let staging: StagingArea
    /// The phone's clock.
    var now: @Sendable () -> Date = Date.init

    init(access: LibraryAccess = .full, afterRequest: LibraryAccess? = nil, secrets: any SecretStore = InMemorySecretStore())
        throws
    {
        self.secrets = secrets
        seeds = try Seeds()
        videos = FakeVideos(access: access, afterRequest: afterRequest)
        staging = StagingArea(root: FileManager.default.temporaryDirectory.appendingPathComponent("am-\(UUID())"))
        engine = FakeEngine(store: seeds.store, staging: staging)
        regia = FakeRegia(.success(Harness.me))
    }

    var memorySecrets: InMemorySecretStore {
        (secrets as? InMemorySecretStore) ?? (secrets as! FlakySecrets).inner
    }

    nonisolated static let event = EventRef(eventID: "ev-19", name: "Mestre 19/12")
    nonisolated static let me = MeOut(deviceID: "DEV1", deviceName: "iPhone", label: "CAM2", assigned: true, event: event)

    /// The dependencies of `model`, to change before building it.
    func dependencies(
        pairing: ScriptedPairing? = nil, me: Result<MeOut, MobileAPIError> = .success(Harness.me)
    ) -> AppDependencies {
        let engine = engine
        let regia = regia
        regia.set(me: me)
        let service = pairing ?? ScriptedPairing(start: .failure(.unreachable), statuses: [])
        return AppDependencies(
            secrets: secrets, store: seeds.store, staging: staging, videos: videos, preferences: prefs,
            makePairingService: { service },
            makeRuntime: { _ in PairedRuntime(regia: regia, engine: engine) }, now: now)
    }

    /// «Invio automatico» left on by an earlier run, in the evening of `Harness.me`.
    func leaveAutoSendOn(since: Date, eventID: String? = Harness.event.eventID) {
        prefs.autoSend = AutoSendState(session: AutoSendSession(since: since, eventID: eventID))
    }

    func model(
        pairing: ScriptedPairing? = nil, me: Result<MeOut, MobileAPIError> = .success(Harness.me)
    ) -> AppModel {
        AppModel(dependencies: dependencies(pairing: pairing, me: me))
    }

    func savePairing(deviceID: String = "DEV1", pin: String = String(repeating: "A", count: 43)) throws {
        try PairingRecordStore(store: secrets).save(Self.record(deviceID: deviceID, pin: pin))
    }

    nonisolated static func record(deviceID: String = "DEV1", pin: String = String(repeating: "A", count: 43)) -> PairingRecord {
        PairingRecord(
            deviceID: deviceID, hosts: ["192.168.1.20"], port: 8711, spkiPin: pin, regiaName: "PC di regia",
            pairedAt: Date())
    }

    /// A pairing the regia accepts at once.
    static func accepting(deviceID: String = "DEV1", label: String? = "CAM2") throws -> ScriptedPairing {
        let sent = PairingRequestSent(
            started: PairingStarted(
                pairingID: Secret("P" + String(repeating: "a", count: 21)), matchCode: "4821", status: .pending,
                expiresAt: Date().addingTimeInterval(120)),
            endpoint: try #require(MobileEndpoint(host: "192.168.1.20", port: 8711)))
        return ScriptedPairing(
            start: .success(sent),
            statuses: [.success(PairingStatusOut(status: .accepted, deviceID: deviceID, label: label))])
    }
}

@MainActor
@Suite("App model", .serialized)
struct AppModelTests {
    @Test("never paired: opens on the camera alone, the regia not in use, nothing runs")
    func notPaired() async throws {
        let h = try Harness()
        let model = h.model()
        #expect(model.sheet == nil)
        await model.start(loop: false)
        #expect(model.connection == .off)
        #expect(await h.engine.calls.isEmpty)
    }

    @Test("paired: opens on the camera, the queue starts, /me gives the label")
    func paired() async throws {
        let h = try Harness()
        try h.savePairing()
        let model = h.model()
        #expect(model.sheet == nil)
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
            try h.secrets.set("session", for: Harness.record(pin: pin).sessionTokenKey)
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
            #expect(h.memorySecrets.keys.contains("upload-token.U1") == kept)
            #expect(try h.secrets.keys(withPrefix: SessionClient.tokenStorageKey).isEmpty, "every session slot gone")
        }
    }

    @Test("Scollega ends while the camera records: the camera stays on the screen")
    func unpairWhileRecording() async throws {
        let h = try Harness()
        try h.savePairing()
        let model = h.model()
        await model.start(loop: false)
        model.isCameraRecording = true
        await model.unpair()
        #expect(model.connection == .notPaired && model.sheet == nil)
        #expect(model.toast.current?.text.contains("collegato") == true)
        model.isCameraRecording = false
        #expect(model.sheet == nil)
    }

    @Test("Scollega: DELETE /me told, tokens, session, key and record gone; delivered stay")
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
        #expect(h.memorySecrets.keys.isEmpty, "every secret of the pairing is gone")
        #expect(model.record == nil && model.connection == .notPaired)
        #expect(model.sheet == .connections)
        #expect(await h.engine.calls.contains("shutdown"), "the old queue stops first")
        #expect(h.regia.unpairCalls == 1, "DELETE /me with the session held (PROTOCOL.md § 11)")
        #expect(h.regia.cancelCalls.isEmpty, "the regia cancels the open uploads itself")
        #expect(h.regia.closed, "the old session ends")
        #expect(model.pendingUnpairings.isEmpty, "done: nothing kept for a retry")
        #expect(try await h.seeds.store.item(live.id) == nil)
        #expect(try await h.seeds.store.item(done.id)?.state == .delivered)
        #expect(model.items.map(\.id) == [done.id])
        #expect(model.toast.current?.kind == .done)
        #expect(model.toast.current?.text.contains("anche in regia") == true)
    }

    @Test("picking: added, already there, unreadable; a refused format stops at once")
    func pick() async throws {
        let h = try Harness()
        h.prefs.usesRegia = true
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
        #expect(model.toast.current?.text == "1 non accettato: vedi Invii")
        #expect(model.toast.current?.kind == .refused)
        let heic = try #require(model.items.first { $0.originalName == "foto.HEIC" })
        #expect(heic.state == .stopped && heic.stopReason == .formatNotAllowed)
    }

    @Test("picking the copy of a Log: never in the queue, and the reason is its own, also with limited access")
    func pickLog() async throws {
        let h = try Harness(access: .limited)
        h.prefs.usesRegia = true
        h.videos.add("a", name: "IMG_1.MOV")
        h.videos.originals = ["log", "log2"]
        let model = h.model()
        await model.start(loop: false)
        await model.addPicked(["a", "log"])
        #expect(model.toast.current?.text == "1 video in coda: parte dopo il collegamento · 1 non è uno Standard: non va in regia")
        await model.addPicked(["log", "log2"])
        #expect(model.items.count == 1 && model.libraryNotice == nil)
        #expect(model.toast.current?.text == "2 non sono Standard: non vanno in regia")
        #expect(model.toast.current?.kind == .refused)
    }

    @Test("picking the copy of a Log that has its Standard: that one is to be picked, and picking it works")
    func pickLogWithStandard() async throws {
        let h = try Harness(access: .full)
        h.prefs.usesRegia = true
        h.videos.add("log", name: "CUT_1.MOV", recordingID: "cam1-A")
        h.videos.add("standard", name: "CUT_1.MOV", recordingID: "cam1-A")
        h.videos.originals = ["log"]
        let model = h.model()
        await model.start(loop: false)
        await model.addPicked(["log"])
        #expect(model.toast.current?.text == "1 non è uno Standard: scegli il suo video Standard")
        #expect(model.items.isEmpty && model.toast.current?.kind == .refused)
        await model.addPicked(["log", "standard"])
        #expect(model.items.map(\.recordingID) == ["cam1-A"])
        #expect(model.toast.current?.text == "1 video in coda: parte dopo il collegamento")
        await model.addPicked(["log"])
        #expect(model.toast.current?.text == "1 era già in lista" && model.items.count == 1)
    }

    @Test("limited access: a picked video outside the allowed ones says why, and how to fix it")
    func pickOutsideSelection() async throws {
        let h = try Harness(access: .limited)
        h.prefs.usesRegia = true
        h.videos.add("a", name: "IMG_1.MOV")
        let model = h.model()
        await model.start(loop: false)
        #expect(await model.prepareToPick())
        await model.addPicked(["a", "not-allowed"])
        #expect(model.toast.current?.text
            == "1 video in coda: parte dopo il collegamento · 1 non è tra i video consentiti all'app: vedi Invii")
        #expect(model.libraryNotice == .outsideSelection)
        #expect(LibraryNotice.outsideSelection.message.contains("Accesso completo"))
        await model.addPicked(["x", "y"])
        #expect(model.toast.current?.text == "2 non sono tra i video consentiti all'app: vedi Invii")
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

    @Test("Invio automatico: with limited access only the app's; with full access only new recordings, never a removed one")
    func autoSend() async throws {
        let limited = try Harness(access: .limited)
        limited.prefs.usesRegia = true
        let onlyTheApp = limited.model()
        await onlyTheApp.setAutoSend(true)
        #expect(onlyTheApp.autoSendSince != nil && onlyTheApp.libraryNotice == .onlyTheApp)
        #expect(
            onlyTheApp.toast.current?.text
                == "Invio automatico acceso: partono solo i video registrati con l'app da adesso.")
        await onlyTheApp.setAutoSend(false)
        #expect(onlyTheApp.libraryNotice == nil)

        let h = try Harness(access: .full)
        h.prefs.usesRegia = true
        let model = h.model()
        await model.start(loop: false)
        await model.setAutoSend(true)
        #expect(model.autoSendSince != nil && h.prefs.autoSend?.session != nil)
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
        #expect(model.autoSendSince == nil && h.prefs.autoSend == AutoSendState())
    }

    @Test("Riprova without a regia says to pair first")
    func retryUnpaired() async throws {
        let h = try Harness()
        h.prefs.usesRegia = true
        let item = try await h.seeds.stopped(.regiaUnreachable)
        let model = h.model()
        await model.start(loop: false)
        await model.perform(.retry, on: item.id)
        #expect(model.toast.current?.text == "Collega prima il telefono alla regia, in Connessioni.")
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
