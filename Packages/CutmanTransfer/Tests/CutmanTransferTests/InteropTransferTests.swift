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

        let folder = TemporaryFolder()
        let secrets = InMemorySecretStore()
        let scheduler = ManualScheduler()
        var configuration = TransferConfiguration()
        configuration.partSize = 8 * mib
        let store = TransferStore(
            modelContainer: try TransferStore.makeContainer(url: folder.url.appendingPathComponent("queue.store")))
        let transport = ForegroundPartTransport(endpoint: phone.endpoint, pin: phone.invite.spkiPin)
        let coordinator = TransferCoordinator(
            store: store, server: session, transport: transport,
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
        #expect(after.state == .stopped)
        #expect(after.stopReason == .regiaNotReady)
        #expect(after.stopMessage?.isEmpty == false, "the regia's own sentence is kept")
        #expect(after.uploadID == nil, "no upload opened")
        #expect(await transport.inFlight(uploadID: "").isEmpty)
        #expect(secrets.keys == [], "no upload token stored")
        #expect(await session.sessionOpenings == 1, "/me opened the session, the 501 did not renew it")
        #expect(UploadRules.stopReason(for: .api(APIError(httpStatus: 501, code: .notImplemented, message: "x")))
            == .regiaNotReady)
    }
}
