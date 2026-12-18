import CryptoKit
import CutmanProtocol
import Foundation
import SwiftData

@testable import CutmanTransfer

let mib: Int64 = 1024 * 1024

/// Deterministic pseudo-random bytes: AES-GCM over zeros with a key made
/// from `seed` (hardware AES, so 20 MiB take milliseconds even in a debug
/// build, where a byte loop takes seconds). Same seed, same bytes.
func testBytes(count: Int, seed: UInt64 = 0x9E37_79B9_7F4A_7C15) -> Data {
    guard count > 0 else { return Data() }
    var seedBytes = seed.littleEndian
    let key = SymmetricKey(data: SHA256.hash(data: Data(bytes: &seedBytes, count: 8)))
    let nonce = try! AES.GCM.Nonce(data: Data(repeating: 0, count: 12))
    // A fresh `Data`: `ciphertext` is a slice whose indexes do not start at 0.
    return Data(try! AES.GCM.seal(Data(count: count), using: key, nonce: nonce).ciphertext)
}

func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

/// A source over bytes in memory, pushed in chunks of `chunkSize`.
struct MemoryChunkSource: ChunkSource {
    let data: Data
    var chunkSize = 1 * 1024 * 1024
    var failAfter: (bytes: Int, error: ChunkSourceError)?

    func read(_ onChunk: @escaping @Sendable (Data) throws -> Void) async throws {
        var offset = 0
        while offset < data.count {
            if let failAfter, offset >= failAfter.bytes { throw failAfter.error }
            let end = min(offset + chunkSize, data.count)
            try onChunk(data.subdata(in: offset..<end))
            offset = end
        }
    }
}

/// A free-space probe that says what the test wants.
struct FixedFreeSpace: FreeSpaceProbe {
    var bytes: Int64?

    func availableBytes(at url: URL) -> Int64? { bytes }
}

/// The tests' Keychain: the in-memory store, whose writes can be made to
/// fail (as the Keychain does before the first unlock).
final class GuardedSecretStore: SecretStore, @unchecked Sendable {
    // @unchecked: `failing` is touched only under `lock`.
    private let lock = NSLock()
    private var failing = false
    let inner: InMemorySecretStore

    init(_ inner: InMemorySecretStore) {
        self.inner = inner
    }

    var failWrites: Bool {
        get { lock.withLock { failing } }
        set { lock.withLock { failing = newValue } }
    }

    func data(for key: String) throws -> Data? { try inner.data(for: key) }

    func set(_ data: Data, for key: String) throws {
        if failWrites { throw SecretStoreError.keychain(-25308) }  // errSecInteractionNotAllowed
        try inner.set(data, for: key)
    }

    func delete(_ key: String) throws { try inner.delete(key) }
    func keys(withPrefix prefix: String) throws -> [String] { try inner.keys(withPrefix: prefix) }
}

/// A temporary folder, deleted when the test's environment goes away.
final class TemporaryFolder: Sendable {
    let url: URL

    init() {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cutman-transfer-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}

/// Everything a coordinator test needs: a fake regia and transport, the
/// staging folder, a store (on disk, so a "relaunch" can reopen it), an
/// in-memory secret store.
struct TestEnvironment {
    let folder = TemporaryFolder()
    let regia = FakeRegia()
    let secrets = InMemorySecretStore()
    let keychain: GuardedSecretStore
    let scheduler = ManualScheduler()
    let staging: StagingArea
    let storeURL: URL
    var configuration: TransferConfiguration
    var freeSpace = FixedFreeSpace(bytes: 100 * 1024 * mib)

    init(partSize: Int64 = 8 * mib) {
        keychain = GuardedSecretStore(secrets)
        staging = StagingArea(root: folder.url.appendingPathComponent("staging", isDirectory: true))
        storeURL = folder.url.appendingPathComponent("queue.store")
        var configuration = TransferConfiguration()
        configuration.partSize = partSize
        configuration.maxStatusPolls = 10
        self.configuration = configuration
    }

    /// A new process: a new container on the same store file, a new transport
    /// (iOS dropped the tasks), a new coordinator.
    func launch() async throws -> (TransferCoordinator, FakePartTransport) {
        let container = try TransferStore.makeContainer(url: storeURL)
        let store = TransferStore(modelContainer: container)
        let transport = FakePartTransport(regia: regia)
        let coordinator = makeCoordinator(store: store, transport: transport)
        await coordinator.attach()
        return (coordinator, transport)
    }

    func video(_ name: String = "IMG_0412.MOV", recording: String = "pk1-recording-a", size: Int64? = nil)
        -> NewTransfer
    {
        NewTransfer(
            recordingID: recording, assetID: "asset-\(recording)", originalName: name,
            creationDate: Date(timeIntervalSince1970: 1_800_000_000), expectedSize: size, automatic: false)
    }
}

/// A one-shot gate: `wait` suspends until `open` (and returns at once after).
final class Gate: @unchecked Sendable {
    // @unchecked: `isOpen` and `waiters` are touched only under `lock`.
    private let lock = NSLock()
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    var isOpen: Bool { lock.withLock { opened } }

    func open() {
        let waiting = lock.withLock {
            opened = true
            defer { waiters = [] }
            return waiters
        }
        for waiter in waiting { waiter.resume() }
    }

    func wait() async {
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            let now = lock.withLock {
                if opened { return true }
                waiters.append(waiter)
                return false
            }
            if now { waiter.resume() }
        }
    }
}

/// Gives the first half of `data`, opens `reached`, waits for `release`,
/// then gives the rest: a preparation the test holds in the middle.
struct GatedChunkSource: ChunkSource {
    let data: Data
    let reached = Gate()
    let release = Gate()

    func read(_ onChunk: @escaping @Sendable (Data) throws -> Void) async throws {
        let half = data.count / 2
        try onChunk(data.subdata(in: 0..<half))
        reached.open()
        await release.wait()
        try onChunk(data.subdata(in: half..<data.count))
    }
}
