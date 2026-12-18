import CutmanInteropSupport
import Foundation
import Testing

@testable import CutmanProtocol
@testable import CutmanTransfer

/// The queue against the REAL regia (cutman-ai's
/// `scripts/mobile_dev_server.py`), through the real `SessionClient` and
/// the real foreground part transport. The regia's upload routes still
/// answer `501 not_implemented` (T16.8 not built): the queue must stop the
/// item as «regia non pronta», with the regia's sentence, and send no part.
/// Opt-in: `scripts/mac-test.sh --interop`; skipped otherwise.
@Suite(
    "Interop: the queue against the real regia (macOS)", .serialized, .timeLimit(.minutes(2)),
    .enabled(if: RegiaHarness.isRequested, "set CUTMAN_INTEROP_HARNESS (scripts/mac-test.sh --interop)"))
struct InteropTransferTests {
    @Test("send: /me through the session, POST /uploads -> 501 -> stopped «regia non pronta»")
    func sendStopsOnNotImplemented() async throws {
        let regia = try RegiaHarness.fromEnvironment()
        let key = SoftwareDeviceKey()
        let phone = try await regia.pair(
            key: key, deviceName: "Interop queue", label: RegiaHarness.uniqueLabel("Q"))
        let session = SessionClient(api: phone.client, deviceID: phone.deviceID, key: key)
        let server = RecordingServer(session)

        let folder = TemporaryFolder()
        let secrets = InMemorySecretStore()
        let scheduler = ManualScheduler()
        var configuration = TransferConfiguration()
        configuration.partSize = 8 * mib
        let store = TransferStore(
            modelContainer: try TransferStore.makeContainer(url: folder.url.appendingPathComponent("queue.store")))
        let transport = CountingTransport(
            ForegroundPartTransport(endpoint: phone.endpoint, pin: phone.invite.spkiPin))
        let coordinator = TransferCoordinator(
            store: store, server: server, transport: transport,
            staging: StagingArea(root: folder.url.appendingPathComponent("staging", isDirectory: true)),
            tokens: UploadTokenVault(store: secrets), freeSpace: FixedFreeSpace(bytes: 100 * 1024 * mib),
            scheduler: scheduler, configuration: configuration)
        await coordinator.attach()

        let data = testBytes(count: Int(20 * mib) + 99)
        let item = try await coordinator.enqueue(
            NewTransfer(
                recordingID: "pk1-interop-queue", assetID: "asset-interop", originalName: "IMG_0002.MOV",
                creationDate: Date(timeIntervalSince1970: 1_800_000_000), expectedSize: Int64(data.count),
                automatic: false))
        let ready = try await coordinator.prepare(item.id, from: MemoryChunkSource(data: data))
        try #require(ready.state == .queued)
        #expect(ready.partHashes.count == 3)

        let after = try await coordinator.send(ready.id)
        // What the regia really answered: /me fine, POST /uploads 501.
        #expect(await server.meCalls == 1)
        let answers = await server.openUploadErrors
        try #require(answers.count == 1, "one POST /uploads, no retry")
        guard case .api(let api) = answers[0] else {
            Issue.record("POST /uploads failed without an answer: \(answers[0])")
            return
        }
        #expect(api.httpStatus == 501)
        #expect(api.code == .notImplemented)
        #expect(api.bodyWasErrorShape)
        #expect(!api.message.isEmpty, "the regia says why")
        // ...and what the queue made of it.
        #expect(after.state == .stopped)
        #expect(after.stopReason == .regiaNotReady)
        #expect(after.stopMessage == api.message, "the regia's own sentence is kept")
        #expect(after.uploadID == nil, "no upload opened")
        #expect(await transport.startCalls == 0, "no part handed to the transport")
        #expect(await transport.partsStarted == 0)
        #expect(secrets.keys == [], "no upload token stored")
        #expect(await session.sessionOpenings == 1, "/me opened the session, the 501 did not renew it")
    }
}

/// The real `SessionClient`, recording what the regia answered.
private actor RecordingServer: UploadServer {
    private let inner: SessionClient
    private(set) var meCalls = 0
    private(set) var openUploadErrors: [MobileAPIError] = []

    init(_ inner: SessionClient) {
        self.inner = inner
    }

    func me() async throws(MobileAPIError) -> MeOut {
        meCalls += 1
        return try await inner.me()
    }

    func openUpload(_ request: UploadCreate) async throws(MobileAPIError) -> UploadOpenResult {
        do {
            return try await inner.openUpload(request)
        } catch {
            openUploadErrors.append(error)
            throw error
        }
    }

    func uploadStatus(uploadID: String) async throws(MobileAPIError) -> UploadStatusOut {
        try await inner.uploadStatus(uploadID: uploadID)
    }

    func cancelUpload(uploadID: String) async throws(MobileAPIError) -> UploadCancelled {
        try await inner.cancelUpload(uploadID: uploadID)
    }
}

/// The real foreground transport, counting what the queue hands it.
private actor CountingTransport: PartTransport {
    private let inner: ForegroundPartTransport
    private(set) var startCalls = 0
    private(set) var partsStarted = 0

    init(_ inner: ForegroundPartTransport) {
        self.inner = inner
    }

    func attach(_ sink: any PartEventSink) async {
        await inner.attach(sink)
    }

    func start(_ parts: [PartUpload], token: Secret) async {
        startCalls += 1
        partsStarted += parts.count
        await inner.start(parts, token: token)
    }

    func inFlight(uploadID: String) async -> Set<Int> {
        await inner.inFlight(uploadID: uploadID)
    }

    func cancel(uploadID: String) async {
        await inner.cancel(uploadID: uploadID)
    }
}
