import CryptoKit
import CutmanProtocol
import CutmanTransfer
import Foundation
import Testing

/// The app's code against the REAL regia, from INSIDE the app process on the
/// simulator: App Transport Security as the app ships it
/// (`NSAllowsLocalNetworking` only) and the pinning of iOS's Security
/// framework against the regia's real self-signed certificate. The device
/// key is the app's own (`DeviceKeyStore`: the Secure Enclave when the
/// simulator has one, else the simulator-only software key). A whole video
/// travels through the app's own queue and foreground transport, and the
/// delivered file (on this Mac's disk, which the simulator can read) is
/// compared with the source.
///
/// Opt-in: `scripts/mac-test.sh --interop` passes the harness line as
/// `TEST_RUNNER_CUTMAN_INTEROP_HARNESS`; skipped otherwise.
@Suite(
    "Interop with the real regia (iOS, in the app)", .serialized, .timeLimit(.minutes(2)),
    .enabled(if: RegiaHarness.isRequested, "set CUTMAN_INTEROP_HARNESS (scripts/mac-test.sh --interop)"))
struct InteropOnIOSTests {
    let regia: RegiaHarness

    init() throws {
        regia = try RegiaHarness.fromEnvironment()
    }

    @Test("pair, accept, session, /me from the app process")
    func pairSessionMe() async throws {
        let key = try DeviceKeyStore.loadOrCreate(in: InMemorySecretStore())
        let label = RegiaHarness.uniqueLabel("IOS")
        let phone = try await regia.pair(key: key, deviceName: "Interop iOS", label: label)
        #expect(phone.label == label)

        let health = try await phone.client.health()
        #expect(health.isCompatibleRegia)

        let session = SessionClient(api: phone.client, deviceID: phone.deviceID, key: key)
        let me = try await session.me()
        #expect(me.deviceID == phone.deviceID)
        #expect(me.deviceName == "Interop iOS")
        #expect(me.assigned)
        #expect(me.label == label)
        #expect(me.event?.eventID == regia.eventID)
        #expect(await session.sessionOpenings == 1)
    }

    @Test("a 20 MiB video through the app's queue and foreground transport: delivered, the same bytes in ingest/")
    func uploadThroughTheQueue() async throws {
        try await deliverThroughTheQueue(evidence: "iOS queue", name: "IMG_0005.MOV") { endpoint, pin in
            ForegroundPartTransport(endpoint: endpoint, pin: pin)
        }
    }

    /// T16.13: the app's own background session (`LiveBackgroundSession`,
    /// the one the app uses): its pin check, its task descriptions, its
    /// completions, on iOS, against the real regia.
    @Test("the same through the app's BACKGROUND session: delivered, the same bytes in ingest/")
    func uploadThroughTheBackgroundSession() async throws {
        try await deliverThroughTheQueue(evidence: "iOS background session", name: "IMG_0006.MOV") { endpoint, pin in
            LiveBackgroundSession.shared.transport(endpoint: endpoint, pin: pin)
        }
    }

    private func deliverThroughTheQueue(
        evidence: String, name: String, transport makeTransport: (MobileEndpoint, String) -> any PartTransport
    ) async throws {
        let key = try DeviceKeyStore.loadOrCreate(in: InMemorySecretStore())
        let label = RegiaHarness.uniqueLabel("IOS")
        let phone = try await regia.pair(key: key, deviceName: "Interop iOS upload", label: label)
        let session = SessionClient(api: phone.client, deviceID: phone.deviceID, key: key)

        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("cutman-interop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // The «recording»: a file on the phone, read by the app's file source.
        let data = Self.pseudoRandomBytes(count: 20 * 1024 * 1024 + 99)
        let video = folder.appendingPathComponent(name)
        try data.write(to: video)
        let sourceHash = Self.hex(SHA256.hash(data: data))

        var configuration = TransferConfiguration()
        configuration.partSize = 8 * 1024 * 1024
        configuration.retryDelay = .milliseconds(300)
        configuration.statusPollInterval = .milliseconds(200)
        configuration.maxStatusPolls = 300
        let secrets = InMemorySecretStore()
        let coordinator = TransferCoordinator(
            store: TransferStore(
                modelContainer: try TransferStore.makeContainer(url: folder.appendingPathComponent("queue.store"))),
            server: session,
            transport: makeTransport(phone.endpoint, phone.invite.spkiPin),
            staging: StagingArea(root: folder.appendingPathComponent("staging", isDirectory: true)),
            tokens: UploadTokenVault(store: secrets), scheduler: TaskStepScheduler(), configuration: configuration)
        await coordinator.attach()

        let item = try await coordinator.enqueue(
            NewTransfer(
                recordingID: "pk1-interop-ios-\(name)", assetID: "asset-interop-ios", originalName: name,
                creationDate: Date(), expectedSize: Int64(data.count), automatic: false))
        let ready = try await coordinator.prepare(item.id, from: FileChunkSource(url: video))
        try #require(ready.state == .queued, "prepared as \(ready.state)")
        #expect(ready.partHashes.count == 3)
        #expect(ready.sha256 == sourceHash)

        _ = try await coordinator.send(item.id)
        var done = ready
        let ends: Set<TransferState> = [.delivered, .stopped, .cancelled]
        let deadline = ContinuousClock.now + .seconds(90)
        while !ends.contains(done.state), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
            done = try #require(try await coordinator.store.item(item.id))
        }
        try #require(done.state == .delivered, "ended \(done.state) \(done.stopText ?? "")")
        #expect(done.confirmedParts == [0, 1, 2] && !done.alreadyReceived)
        #expect(secrets.keys.isEmpty, "the upload token deleted")

        let uploadID = try #require(done.uploadID)
        let row = try await regia.upload(uploadID)
        #expect(row.status == "delivered" && row.deviceID == phone.deviceID)
        let finalName = try #require(row.finalName)
        #expect(finalName == "\(label)_\(name)")
        let delivered = regia.ingestDirectory.appendingPathComponent(finalName)
        let deliveredHash = try RegiaHarness.sha256Hex(ofFileAt: delivered)
        #expect(deliveredHash == sourceHash, "the delivered file is the source")
        RegiaHarness.evidence("\(evidence): source sha256 \(sourceHash), delivered \(finalName) sha256 \(deliveredHash)")
        #expect(await session.sessionOpenings == 1)
    }

    /// Random bytes, fast (hardware AES over zeros with a random key).
    private static func pseudoRandomBytes(count: Int) -> Data {
        let nonce = try! AES.GCM.Nonce(data: Data(repeating: 0, count: 12))
        return Data(try! AES.GCM.seal(Data(count: count), using: SymmetricKey(size: .bits256), nonce: nonce).ciphertext)
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    @Test("a wrong pin is refused by iOS before any request: the QR's code is not spent")
    func wrongPin() async throws {
        let invite = try PairingInvite(uri: try await regia.openPairingWindow())
        let endpoint = try #require(invite.endpoints.first)
        let wrongPin = String(repeating: "A", count: 43)
        let key = try DeviceKeyStore.loadOrCreate(in: InMemorySecretStore())
        let request = PairingRequest(
            code: invite.code, deviceName: "Interop iOS wrong pin", publicKey: key.publicKeyBase64, platform: .ios,
            osVersion: "26.3", appVersion: "0.1.0")
        // The real code, under the wrong pin: refused in the TLS handshake.
        await #expect(throws: MobileAPIError.serverIdentityMismatch) {
            try await MobileAPIClient(endpoint: endpoint, pin: wrongPin).startPairing(request)
        }
        let state = try await regia.pairingState()
        #expect(state.windowOpen)
        #expect(state.windowUsed == false, "the QR's code was not spent")
        // The same code then pairs with the right pin.
        let started = try await MobileAPIClient(endpoint: endpoint, pin: invite.spkiPin).startPairing(request)
        #expect(started.status == .pending)
        #expect(try await regia.pairingState().matchCode == started.matchCode)
        try await regia.closePairingWindow()  // the request stays undecided: expire it
    }
}
