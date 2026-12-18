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

/// Counts the waits instead of waiting.
actor CountingSleeper: Sleeper {
    private(set) var waits: [Duration] = []

    func sleep(for duration: Duration) async {
        waits.append(duration)
    }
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
    let sleeper = CountingSleeper()
    let staging: StagingArea
    let storeURL: URL
    var configuration: TransferConfiguration
    var freeSpace = FixedFreeSpace(bytes: 100 * 1024 * mib)

    init(partSize: Int64 = 8 * mib) {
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
        let coordinator = TransferCoordinator(
            store: store, server: regia, transport: transport, staging: staging,
            tokens: UploadTokenVault(store: secrets), freeSpace: freeSpace, sleeper: sleeper,
            configuration: configuration)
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
