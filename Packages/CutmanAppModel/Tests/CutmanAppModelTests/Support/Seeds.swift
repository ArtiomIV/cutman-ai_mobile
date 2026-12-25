import CryptoKit
import CutmanAppModel
import CutmanProtocol
import CutmanTransfer
import Foundation

/// Queue items in a given state, built through the store's public API and
/// its state machine (as the coordinator would leave them).
struct Seeds {
    let store: TransferStore
    static let partSize: Int64 = 64 * 1024 * 1024

    init() throws {
        store = TransferStore(modelContainer: try TransferStore.makeContainer(url: nil))
    }

    /// A recording of the app's own camera (automatic too).
    func camera() async throws -> TransferItem { try await toPrepare(automatic: true, prefix: "cam1-") }

    func toPrepare(
        _ name: String = "IMG_0412.MOV", size: Int64 = 1_800_000_000, automatic: Bool = false, prefix: String = "pk1-"
    ) async throws -> TransferItem {
        try await store.enqueue(
            NewTransfer(
                recordingID: prefix + UUID().uuidString, assetID: "asset-" + UUID().uuidString, originalName: name,
                creationDate: Date(), expectedSize: size, automatic: automatic),
            partSize: Self.partSize)
    }

    func preparing(_ name: String = "IMG_0412.MOV", size: Int64 = 1_800_000_000, automatic: Bool = false) async throws -> TransferItem {
        let item = try await toPrepare(name, size: size, automatic: automatic)
        return try await store.update(item.id, event: .startPreparation)
    }

    func queued(_ name: String = "IMG_0412.MOV", size: Int64 = 1_800_000_000, automatic: Bool = false) async throws -> TransferItem {
        let item = try await preparing(name, size: size, automatic: automatic)
        let plan = try PartPlan(fileSize: size, partSize: Self.partSize)
        var patch = TransferPatch()
        patch.size = size
        patch.sha256 = String(repeating: "a", count: 64)
        patch.partHashes = Array(repeating: String(repeating: "b", count: 64), count: plan.partCount)
        return try await store.update(item.id, event: .prepared, patch)
    }

    /// Sending, with the first `confirmed` parts confirmed by the regia.
    func sending(
        _ name: String = "IMG_0412.MOV", size: Int64 = 1_800_000_000, confirmed: Int, eventID: String = "evening-1",
        automatic: Bool = false
    ) async throws -> TransferItem {
        let item = try await queued(name, size: size, automatic: automatic)
        var patch = TransferPatch()
        patch.uploadID = "U" + String(UUID().uuidString.prefix(21))
        patch.eventID = eventID
        patch.confirmedParts = Array(0..<confirmed)
        return try await store.update(item.id, event: .uploadOpened, patch)
    }

    /// All parts confirmed: «in verifica».
    func verifying(_ name: String = "IMG_0411.MOV", size: Int64 = 640_000_000) async throws -> TransferItem {
        let plan = try PartPlan(fileSize: size, partSize: Self.partSize)
        return try await sending(name, size: size, confirmed: plan.partCount)
    }

    func delivered(_ name: String = "IMG_0410.MOV", size: Int64 = 1_100_000_000, already: Bool = false, automatic: Bool = false) async throws
        -> TransferItem
    {
        let item = try await sending(name, size: size, confirmed: 1, automatic: automatic)
        var patch = TransferPatch()
        patch.alreadyReceived = already
        return try await store.update(item.id, event: .delivered, patch)
    }

    func stopped(
        _ reason: StopReason, name: String = "IMG_0414.MOV", eventID: String? = nil, code: APIErrorCode? = nil,
        message: String? = nil, automatic: Bool = false
    ) async throws -> TransferItem {
        let item = try await queued(name, size: 2_400_000_000, automatic: automatic)
        var patch = TransferPatch()
        if let eventID {
            patch.uploadID = "U" + String(UUID().uuidString.prefix(21))
            patch.eventID = eventID
        }
        patch.stopMessage = message
        patch.stopCode = code
        return try await store.update(item.id, event: .stop(reason), patch)
    }

    func cancelled() async throws -> TransferItem {
        let item = try await toPrepare()
        return try await store.update(item.id, event: .cancel)
    }
}

/// A software P-256 key for the tests (the app's is in the Secure Enclave).
struct TestKey: DeviceKey {
    let key = P256.Signing.PrivateKey()
    var publicKeyDER: Data { key.publicKey.derRepresentation }
    func sign(_ message: Data) throws -> Data { try key.signature(for: message).derRepresentation }
}

/// A valid pairing QR (32-byte pin, 16-byte code).
func inviteURI(
    hosts: [String] = ["192.168.1.20", "10.42.0.1"], port: Int = 8711, name: String = "PC%20di%20regia",
    version: String = "1", code: String = String(repeating: "B", count: 21) + "A"
) -> String {
    let pin = String(repeating: "A", count: 43)
    let hostItems = hosts.map { "host=\($0)" }.joined(separator: "&")
    return "cutman://pair?v=\(version)&\(hostItems)&port=\(port)&spki=\(pin)&code=\(code)&name=\(name)"
}

func invite() throws -> PairingInvite {
    try PairingInvite(uri: inviteURI())
}
