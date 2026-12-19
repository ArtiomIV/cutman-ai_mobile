import CutmanInteropSupport
import Foundation
import Testing

@testable import CutmanProtocol
@testable import CutmanTransfer

/// The queue against the REAL regia (cutman-ai's
/// `scripts/mobile_dev_server.py`), through the app's own code path: the
/// real `SessionClient`, the real `TransferCoordinator` with the app's
/// scheduler (real tasks, real waits) and the real foreground part transport
/// (pinned `URLSession`). A 20 MiB video travels as three 8 MiB parts; the
/// file the regia delivers into the evening's ingest folder is compared,
/// SHA-256 against SHA-256, with the source.
/// Opt-in: `scripts/mac-test.sh --interop`; skipped otherwise.
@Suite(
    "Interop: the queue against the real regia (macOS)", .serialized, .timeLimit(.minutes(2)),
    .enabled(if: RegiaHarness.isRequested, "set CUTMAN_INTEROP_HARNESS (scripts/mac-test.sh --interop)"))
struct InteropTransferTests {
    /// 20 MiB + 99 bytes: parts of 8, 8 and 4 MiB + 99 (the smallest part size).
    static let videoSize = Int(20 * mib) + 99

    @Test("a 20 MiB video through the queue: 201, three parts, verifying, delivered, the same bytes in ingest/")
    func wholeVideoDelivered() async throws {
        let regia = try RegiaHarness.fromEnvironment()
        let queue = try await LiveQueue.paired(regia, labelPrefix: "Q")
        let data = testBytes(count: Self.videoSize, seed: .random(in: 1...UInt64.max))
        let item = try await queue.prepared(data, name: "IMG_0002.MOV", recording: "pk1-interop-whole")
        #expect(item.partHashes.count == 3)
        // A copy of part 0, to knock on the upload once it is over.
        let spare = queue.folder.url.appendingPathComponent("spare-part-0")
        try FileManager.default.copyItem(at: queue.staging.partURL(for: item.id, index: 0), to: spare)

        _ = try await queue.coordinator.send(item.id)
        let done = try await queue.waitForEnd(item.id)
        try #require(
            done.state == .delivered, "ended \(done.state) \(done.stopReason?.rawValue ?? "") \(done.stopText ?? "")")

        // What the regia answered, step by step.
        let opens = await queue.server.opens
        try #require(opens.count == 1)
        #expect(opens[0].isNew, "201: a new upload")
        #expect(opens[0].upload.status == .receiving && opens[0].upload.receivedParts.isEmpty)
        let uploadID = opens[0].upload.uploadID
        let events = await queue.transport.events
        #expect(await queue.transport.startCalls == [[0, 1, 2]], "every part at once, none twice")
        #expect(Set(events.map(\.index)) == [0, 1, 2] && events.count == 3)
        let answers = events.compactMap { try? $0.result.get() }
        try #require(answers.count == 3, "every part answered 200: \(events.map(\.result))")
        #expect(answers.allSatisfy { $0.uploadID == uploadID && $0.partCount == 3 })
        #expect(answers.filter { $0.status == .verifying }.count == 1, "the last part verified answers «verifying»")
        #expect(answers.filter { $0.status == .receiving }.count == 2)
        let statuses = await queue.server.statuses.map(\.status)
        #expect(statuses.last == .delivered, "GET /uploads/{id} until delivered: \(statuses)")
        #expect(statuses.allSatisfy { $0 == .verifying || $0 == .delivered }, "\(statuses)")

        // What the queue made of it.
        #expect(done.uploadID == uploadID && done.confirmedParts == [0, 1, 2])
        #expect(!done.alreadyReceived)
        #expect(queue.staging.itemIDsOnDisk().isEmpty, "every part file deleted")
        #expect(queue.secrets.keys.isEmpty, "the upload token deleted")

        // The file in the evening: its name, its bytes.
        let row = try await regia.upload(uploadID)
        #expect(row.status == "delivered" && row.deviceID == queue.phone.deviceID)
        let finalName = try #require(row.finalName)
        #expect(finalName == "\(queue.label)_IMG_0002.MOV")
        try queue.expectDelivered(finalName, sameAs: data, item: done)

        // The same recording again, after delivery: 200 «delivered», no token.
        let request = try #require(await queue.server.requests.first)
        let again = try await queue.session.openUpload(request)
        #expect(!again.isNew, "200, not 201")
        #expect(again.upload.uploadID == uploadID && again.upload.status == .delivered)
        #expect(again.upload.uploadToken == nil, "nothing to send")

        // ...and through a fresh queue of the same phone (e.g. the app
        // reinstalled): «già ricevuto», no part sent, no second file.
        let second = try await LiveQueue.make(regia, phone: queue.phone, key: queue.key, label: queue.label)
        let resent = try await second.prepared(data, name: "IMG_0002.MOV", recording: "pk1-interop-whole")
        let received = try await second.coordinator.send(resent.id)
        #expect(received.state == .delivered && received.alreadyReceived)
        #expect(received.uploadID == uploadID)
        #expect(await second.transport.startCalls.isEmpty, "no part sent")
        #expect(second.secrets.keys.isEmpty)
        #expect(second.staging.itemIDsOnDisk().isEmpty)
        let files = try FileManager.default.contentsOfDirectory(atPath: regia.ingestDirectory.path)
        #expect(files.filter { $0.hasPrefix("\(queue.label)_") } == [finalName], "one file, no «_2» copy")

        // A part sent after the end: 409 upload_closed. The regia answers on
        // the request's head and closes the connection (PROTOCOL.md § 1), so
        // URLSession may report the connection's end instead of the answer;
        // either way the regia keeps nothing.
        let token = try #require(opens[0].upload.uploadToken)
        let late = try await LiveQueue.sendDirectly(
            PartUpload(
                itemID: item.id, epoch: 99, uploadID: uploadID, index: 0, fileURL: spare, length: 8 * mib,
                sha256: item.partHashes[0]),
            token: token, phone: queue.phone)
        switch late {
        case .failure(.api(let api)):
            #expect(api.httpStatus == 409 && api.code == .uploadClosed, "\(api.httpStatus) \(api.code.rawValue)")
            RegiaHarness.evidence("PUT after delivery: \(api.httpStatus) \(api.code.rawValue)")
        case .failure(.transport(let code)):
            RegiaHarness.evidence("PUT after delivery: connection ended before the answer (URLError \(code.rawValue))")
        default:
            Issue.record("a part after delivery was not refused: \(late)")
        }
        #expect(try await regia.upload(uploadID).status == "delivered")
    }

    @Test("the foreground transport alone: a verified part again is 200 (idempotent), a wrong X-Part-SHA256 422, out of the evening 403")
    func partsIdempotentAndChecked() async throws {
        let regia = try RegiaHarness.fromEnvironment()
        let key = SoftwareDeviceKey()
        let label = RegiaHarness.uniqueLabel("T")
        let phone = try await regia.pair(key: key, deviceName: "Interop transport", label: label)
        let session = SessionClient(api: phone.client, deviceID: phone.deviceID, key: key)
        let folder = TemporaryFolder()
        let data = testBytes(count: Self.videoSize, seed: .random(in: 1...UInt64.max))
        let partSize = 8 * mib
        let parts = try LiveQueue.writeParts(of: data, partSize: partSize, into: folder.url)
        try #require(parts.count == 3)
        let opened = try await session.openUpload(
            UploadCreate(
                eventID: regia.eventID, recordingID: "pk1-interop-parts", originalName: "IMG_0003.MOV",
                size: Int64(data.count), sha256: sha256Hex(data), partSize: partSize, partCount: 3))
        #expect(opened.isNew)
        let uploadID = opened.upload.uploadID
        let token = try #require(opened.upload.uploadToken)
        let itemID = UUID()
        func part(_ index: Int, sha256: String? = nil) -> PartUpload {
            PartUpload(
                itemID: itemID, epoch: 1, uploadID: uploadID, index: index, fileURL: parts[index].url,
                length: parts[index].length, sha256: sha256 ?? parts[index].sha256)
        }

        // Parts 0 and 1: verified.
        let zero = try await LiveQueue.sendDirectly(part(0), token: token, phone: phone).get()
        #expect(zero.status == .receiving && zero.receivedCount == 1)
        let one = try await LiveQueue.sendDirectly(part(1), token: token, phone: phone).get()
        #expect(one.status == .receiving && one.receivedCount == 2)
        // Part 0 again: 200, the body discarded, nothing changes.
        let again = try await LiveQueue.sendDirectly(part(0), token: token, phone: phone).get()
        #expect(again.part == 0 && again.status == .receiving && again.receivedCount == 2)
        // Part 2 with another part's hash: 422 checksum_mismatch, nothing kept.
        let wrong = try await LiveQueue.sendDirectly(part(2, sha256: parts[0].sha256), token: token, phone: phone)
        guard case .failure(.api(let api)) = wrong else {
            Issue.record("a wrong X-Part-SHA256 was not refused with an answer: \(wrong)")
            return
        }
        #expect(api.httpStatus == 422 && api.code == .checksumMismatch)
        #expect(api.bodyWasErrorShape && !api.message.isEmpty)
        let between = try await phone.client.uploadStatus(uploadID: uploadID, token: token)
        #expect(between.status == .receiving && between.receivedParts == [0, 1])
        // Taken out of the evening («Togli dalla serata»): a part is refused
        // 403 not_assigned on its head, nothing kept; back in, it goes on.
        try await regia.removeFromEvening(deviceID: phone.deviceID)
        let outside = try await LiveQueue.sendDirectly(part(2), token: token, phone: phone)
        switch outside {
        case .failure(.api(let api)):
            #expect(api.httpStatus == 403 && api.code == .notAssigned, "\(api.httpStatus) \(api.code.rawValue)")
            RegiaHarness.evidence("PUT while out of the evening: \(api.httpStatus) \(api.code.rawValue)")
        case .failure(.transport(let code)):
            RegiaHarness.evidence("PUT while out of the evening: connection ended before the answer (URLError \(code.rawValue))")
        default:
            Issue.record("a part of a phone out of the evening was not refused: \(outside)")
        }
        try await regia.addToEvening(deviceID: phone.deviceID, label: label)
        #expect(try await phone.client.uploadStatus(uploadID: uploadID, token: token).receivedParts == [0, 1])
        // Part 2 right: the last one, «verifying»; then GET until delivered.
        let last = try await LiveQueue.sendDirectly(part(2), token: token, phone: phone).get()
        #expect(last.status == .verifying && last.receivedCount == 3)
        let end = try await LiveQueue.pollUntilFinal(uploadID: uploadID, token: token, client: phone.client)
        #expect(end.status == .delivered && end.receivedParts == [0, 1, 2])
        let row = try await regia.upload(uploadID)
        let finalName = try #require(row.finalName)
        #expect(finalName == "\(label)_IMG_0003.MOV")
        let deliveredHash = try RegiaHarness.sha256Hex(ofFileAt: regia.ingestDirectory.appendingPathComponent(finalName))
        #expect(deliveredHash == sha256Hex(data))
        RegiaHarness.evidence(
            "transport alone: source sha256 \(sha256Hex(data)), delivered \(finalName) sha256 \(deliveredHash)")
    }

    @Test("a part file changed on the phone: 422 at every send, stopped «rifiutato», «Riprova» copies it again and resumes")
    func checksumMismatchThroughTheQueue() async throws {
        let regia = try RegiaHarness.fromEnvironment()
        let queue = try await LiveQueue.paired(regia, labelPrefix: "C")
        let data = testBytes(count: Self.videoSize, seed: .random(in: 1...UInt64.max))
        let item = try await queue.prepared(data, name: "IMG_0004.MOV", recording: "pk1-interop-checksum")
        // One byte of part 1 changes on disk after its hash was taken.
        let damaged = queue.staging.partURL(for: item.id, index: 1)
        var bytes = try Data(contentsOf: damaged)
        bytes[1000] ^= 0xFF
        try bytes.write(to: damaged)

        _ = try await queue.coordinator.send(item.id)
        let stopped = try await queue.waitForEnd(item.id)
        try #require(stopped.state == .stopped, "ended \(stopped.state)")
        #expect(stopped.stopReason == .uploadFailed)
        #expect(stopped.stopText == StopReason.uploadFailed.label)
        let refusals = await queue.transport.events.filter { $0.index == 1 }
        #expect(refusals.count == queue.configuration.maxPartAttempts, "sent \(refusals.count) times")
        for refusal in refusals {
            guard case .failure(.api(let api)) = refusal.result else {
                Issue.record("part 1 ended without the regia's answer: \(refusal.result)")
                continue
            }
            #expect(api.httpStatus == 422 && api.code == .checksumMismatch)
        }
        #expect(await queue.transport.startCalls == [[0, 1, 2], [1], [1]], "only the refused part is sent again")
        let uploadID = try #require(stopped.uploadID, "the upload is kept: the regia has parts 0 and 2")
        #expect(queue.staging.itemIDsOnDisk().isEmpty, "the parts are written again")
        let row = try await regia.upload(uploadID)
        #expect(row.status == "receiving" && row.receivedCount == 2)

        // «Riprova»: copied again from the source, the same upload resumed, only part 1 sent.
        #expect(try await queue.coordinator.retry(item.id).state == .toPrepare)
        let ready = try await queue.coordinator.prepare(item.id, from: MemoryChunkSource(data: data))
        try #require(ready.state == .queued)
        _ = try await queue.coordinator.send(item.id)
        let done = try await queue.waitForEnd(item.id)
        try #require(done.state == .delivered, "ended \(done.state) \(done.stopText ?? "")")
        let opens = await queue.server.opens
        #expect(opens.count == 2 && opens.last?.isNew == false, "the second POST resumes (200)")
        #expect(opens.last?.upload.uploadID == uploadID && opens.last?.upload.receivedParts == [0, 2])
        #expect(await queue.transport.startCalls.last == [1])
        let finalName = try #require(try await regia.upload(uploadID).finalName)
        #expect(finalName == "\(queue.label)_IMG_0004.MOV")
        try queue.expectDelivered(finalName, sameAs: data, item: done)
    }
}

// MARK: - The app's queue, live

/// A queue as the app builds it, on the real regia: a paired phone, its
/// `SessionClient`, the coordinator with the app's scheduler and the real
/// foreground transport. Only the stores are the tests' (a temporary folder,
/// an in-memory secret store) and the waits are short.
private struct LiveQueue {
    let regia: RegiaHarness
    let phone: PairedPhone
    let key: SoftwareDeviceKey
    let label: String
    let session: SessionClient
    let server: RecordingServer
    let transport: RecordingTransport
    let coordinator: TransferCoordinator
    let staging: StagingArea
    let secrets: InMemorySecretStore
    let folder: TemporaryFolder
    let configuration: TransferConfiguration

    /// A newly paired phone (label `<prefix>-xxxxxx`) and its queue.
    static func paired(_ regia: RegiaHarness, labelPrefix: String) async throws -> LiveQueue {
        let key = SoftwareDeviceKey()
        let label = RegiaHarness.uniqueLabel(labelPrefix)
        let phone = try await regia.pair(key: key, deviceName: "Interop queue \(labelPrefix)", label: label)
        return try await make(regia, phone: phone, key: key, label: label)
    }

    /// A new queue (own store, staging, secrets, session) for `phone`.
    static func make(_ regia: RegiaHarness, phone: PairedPhone, key: SoftwareDeviceKey, label: String) async throws
        -> LiveQueue
    {
        let session = SessionClient(api: phone.client, deviceID: phone.deviceID, key: key)
        let server = RecordingServer(session)
        let folder = TemporaryFolder()
        let secrets = InMemorySecretStore()
        var configuration = TransferConfiguration()
        configuration.partSize = 8 * mib
        configuration.retryDelay = .milliseconds(300)
        configuration.statusPollInterval = .milliseconds(200)
        configuration.maxStatusPolls = 300
        let store = TransferStore(
            modelContainer: try TransferStore.makeContainer(url: folder.url.appendingPathComponent("queue.store")))
        let staging = StagingArea(root: folder.url.appendingPathComponent("staging", isDirectory: true))
        let transport = RecordingTransport(ForegroundPartTransport(endpoint: phone.endpoint, pin: phone.invite.spkiPin))
        let coordinator = TransferCoordinator(
            store: store, server: server, transport: transport, staging: staging,
            tokens: UploadTokenVault(store: secrets), freeSpace: FixedFreeSpace(bytes: 100 * 1024 * mib),
            scheduler: TaskStepScheduler(), configuration: configuration)
        await coordinator.attach()
        return LiveQueue(
            regia: regia, phone: phone, key: key, label: label, session: session, server: server,
            transport: transport, coordinator: coordinator, staging: staging, secrets: secrets, folder: folder,
            configuration: configuration)
    }

    /// Enqueued and prepared (parts written, hashed): «in coda».
    func prepared(_ data: Data, name: String, recording: String) async throws -> TransferItem {
        let item = try await coordinator.enqueue(
            NewTransfer(
                recordingID: recording, assetID: "asset-\(recording)", originalName: name,
                creationDate: Date(timeIntervalSince1970: 1_800_000_000), expectedSize: Int64(data.count),
                automatic: false))
        let ready = try await coordinator.prepare(item.id, from: MemoryChunkSource(data: data))
        try #require(ready.state == .queued, "prepared as \(ready.state)")
        return ready
    }

    /// Waits (bounded) until the item is delivered, stopped or cancelled.
    func waitForEnd(_ id: UUID, timeout: Duration = .seconds(90)) async throws -> TransferItem {
        let deadline = ContinuousClock.now + timeout
        let ends: Set<TransferState> = [.delivered, .stopped, .cancelled]
        while true {
            let item = try #require(try await coordinator.store.item(id))
            if ends.contains(item.state) || ContinuousClock.now >= deadline {
                return item
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    /// The delivered file is in the evening's ingest folder, byte for byte the source.
    func expectDelivered(_ finalName: String, sameAs data: Data, item: TransferItem) throws {
        let url = regia.ingestDirectory.appendingPathComponent(finalName)
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int
        #expect(size == data.count)
        let source = sha256Hex(data)
        let delivered = try RegiaHarness.sha256Hex(ofFileAt: url)
        #expect(item.sha256 == source, "the queue hashed the source")
        #expect(delivered == source, "the delivered file is the source")
        RegiaHarness.evidence("queue: source sha256 \(source), delivered \(finalName) sha256 \(delivered)")
    }

    /// `data` cut into part files of `partSize` (the last one shorter).
    static func writeParts(of data: Data, partSize: Int64, into folder: URL) throws
        -> [(url: URL, length: Int64, sha256: String)]
    {
        var parts: [(url: URL, length: Int64, sha256: String)] = []
        for (index, start) in stride(from: 0, to: data.count, by: Int(partSize)).enumerated() {
            let slice = data.subdata(in: start..<min(start + Int(partSize), data.count))
            let url = folder.appendingPathComponent("part-\(index)")
            try slice.write(to: url)
            parts.append((url, Int64(slice.count), sha256Hex(slice)))
        }
        return parts
    }

    /// One part through a fresh real foreground transport, outside any queue.
    static func sendDirectly(_ part: PartUpload, token: Secret, phone: PairedPhone) async throws
        -> Result<PartReceived, PartFailure>
    {
        let transport = ForegroundPartTransport(endpoint: phone.endpoint, pin: phone.invite.spkiPin)
        let collector = EventCollector()
        await transport.attach(collector)
        await transport.start([part], token: token)
        let deadline = ContinuousClock.now + .seconds(60)
        while await collector.events.isEmpty {
            guard ContinuousClock.now < deadline else { throw HarnessError("no answer for part \(part.index)") }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try #require(await collector.events.first).result
    }

    /// `GET /uploads/{id}` with the upload token until the state is final.
    static func pollUntilFinal(uploadID: String, token: Secret, client: MobileAPIClient) async throws
        -> UploadStatusOut
    {
        let deadline = ContinuousClock.now + .seconds(60)
        while true {
            let status = try await client.uploadStatus(uploadID: uploadID, token: token)
            let open = status.status == .verifying || status.status == .receiving
            if !open || ContinuousClock.now >= deadline {
                return status
            }
            try await Task.sleep(for: .milliseconds(200))
        }
    }
}

/// The real `SessionClient`, recording what the regia answered.
private actor RecordingServer: UploadServer {
    private let inner: SessionClient
    private(set) var requests: [UploadCreate] = []
    private(set) var opens: [UploadOpenResult] = []
    private(set) var statuses: [UploadStatusOut] = []

    init(_ inner: SessionClient) {
        self.inner = inner
    }

    func me() async throws(MobileAPIError) -> MeOut {
        try await inner.me()
    }

    func openUpload(_ request: UploadCreate) async throws(MobileAPIError) -> UploadOpenResult {
        requests.append(request)
        let result = try await inner.openUpload(request)
        opens.append(result)
        return result
    }

    func uploadStatus(uploadID: String, timeout: Duration?) async throws(MobileAPIError) -> UploadStatusOut {
        let status = try await inner.uploadStatus(uploadID: uploadID, timeout: timeout)
        statuses.append(status)
        return status
    }

    func cancelUpload(uploadID: String) async throws(MobileAPIError) -> UploadCancelled {
        try await inner.cancelUpload(uploadID: uploadID)
    }
}

/// The real foreground transport, recording what the queue hands it and
/// every event it sends back (before the queue sees it).
private actor RecordingTransport: PartTransport {
    private let inner: ForegroundPartTransport
    private let tap = EventTap()
    private(set) var startCalls: [[Int]] = []

    init(_ inner: ForegroundPartTransport) {
        self.inner = inner
    }

    var events: [PartEvent] {
        get async { await tap.events }
    }

    func attach(_ sink: any PartEventSink) async {
        await tap.forward(to: sink)
        await inner.attach(tap)
    }

    func start(_ parts: [PartUpload], token: Secret) async {
        startCalls.append(parts.map(\.index))
        await inner.start(parts, token: token)
    }

    func inFlight(uploadID: String) async -> Set<Int> {
        await inner.inFlight(uploadID: uploadID)
    }

    func cancel(uploadID: String) async {
        await inner.cancel(uploadID: uploadID)
    }

    func invalidate() async {
        await inner.invalidate()
    }
}

/// Records each event, then hands it to the queue.
private actor EventTap: PartEventSink {
    private weak var sink: (any PartEventSink)?
    private(set) var events: [PartEvent] = []

    func forward(to sink: any PartEventSink) {
        self.sink = sink
    }

    func handle(_ event: PartEvent) async {
        events.append(event)
        await sink?.handle(event)
    }
}
