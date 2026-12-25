import CutmanProtocol
import Foundation
import SwiftData
import Testing

@testable import CutmanTransfer

@Suite("Persistent queue (SwiftData)")
struct TransferStoreTests {
    private let video = NewTransfer(
        recordingID: "pk1-abc", assetID: "ABCD-1234/L0/001", originalName: "IMG_0412.MOV",
        creationDate: Date(timeIntervalSince1970: 1_800_000_000), expectedSize: 123_456, automatic: true)

    private func memoryStore() throws -> TransferStore {
        TransferStore(modelContainer: try TransferStore.makeContainer(url: nil))
    }

    @Test("a new item: every field as given, state «da preparare»")
    func enqueueFields() async throws {
        let store = try memoryStore()
        let item = try await store.enqueue(video, partSize: 8 * mib)
        #expect(item.recordingID == "pk1-abc")
        #expect(item.assetID == "ABCD-1234/L0/001")
        #expect(item.originalName == "IMG_0412.MOV")
        #expect(item.creationDate == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(item.expectedSize == 123_456)
        #expect(item.automatic)
        #expect(item.state == .toPrepare)
        #expect(item.partSize == 8 * mib)
        #expect(item.stopReason == nil && item.uploadID == nil && item.sha256 == nil)
        #expect(try await store.item(item.id) == item)
    }

    @Test("an automatic one picked by hand is no longer automatic; never the other way")
    func pickedByHand() async throws {
        let store = try TransferStore(modelContainer: TransferStore.makeContainer(url: nil))
        var new = NewTransfer(
            recordingID: "pk1-a", assetID: "a", originalName: "A.MOV", creationDate: nil, expectedSize: 1, automatic: true)
        let first = try await store.enqueue(new)
        #expect(first.automatic)
        new.automatic = false
        let picked = try await store.enqueue(new)
        #expect(picked.id == first.id && !picked.automatic)
        new.automatic = true
        #expect(try await store.enqueue(new).automatic == false)
    }

    @Test("the same recording is queued once; after a cancel it can be queued again")
    func enqueueIsIdempotent() async throws {
        let store = try memoryStore()
        let first = try await store.enqueue(video)
        let again = try await store.enqueue(video)
        #expect(again.id == first.id)
        #expect(try await store.items().count == 1)
        try await store.update(first.id, event: .cancel)
        let fresh = try await store.enqueue(video)
        #expect(fresh.id != first.id)
        #expect(try await store.items().count == 2)
    }

    @Test("looking up an upload id finds the live item, never an ended one that still names it")
    func itemByUploadIgnoresEndedItems() async throws {
        let store = try memoryStore()
        let uploadID = "3uLvTqFU_bQV6zczkl_1EQ"
        var holds = TransferPatch()
        holds.uploadID = uploadID
        let ended = try await store.enqueue(video)
        try await store.update(ended.id, holds)
        try await store.update(ended.id, event: .cancel)
        #expect(try await store.item(uploadID: uploadID) == nil)
        let live = try await store.enqueue(video)
        try await store.update(live.id, holds)
        #expect(try await store.item(uploadID: uploadID)?.id == live.id)
    }

    @Test("the upload epoch is kept and changed only by a patch")
    func uploadEpoch() async throws {
        let store = try memoryStore()
        let item = try await store.enqueue(video)
        #expect(item.uploadEpoch == 0)
        var patch = TransferPatch()
        patch.uploadEpoch = 3
        #expect(try await store.update(item.id, patch).uploadEpoch == 3)
        #expect(try await store.update(item.id, event: .startPreparation).uploadEpoch == 3)
    }

    @Test("a refused transition changes nothing")
    func illegalTransitionSavesNothing() async throws {
        let store = try memoryStore()
        let item = try await store.enqueue(video)
        var patch = TransferPatch()
        patch.uploadID = "should-not-be-saved"
        await #expect(throws: TransferStoreError.illegal(IllegalTransition(from: .toPrepare, event: .delivered))) {
            try await store.update(item.id, event: .delivered, patch)
        }
        let reread = try #require(try await store.item(item.id))
        #expect(reread.state == .toPrepare)
        #expect(reread.uploadID == nil)
    }

    @Test("unknown item")
    func notFound() async throws {
        let store = try memoryStore()
        let id = UUID()
        await #expect(throws: TransferStoreError.notFound(id)) { try await store.update(id, event: .cancel) }
        #expect(try await store.item(id) == nil)
    }

    @Test("confirmed parts are merged, sorted and never repeated")
    func confirmMerges() async throws {
        let store = try memoryStore()
        let item = try await store.enqueue(video)
        var patch = TransferPatch()
        patch.confirm = [3, 1]
        try await store.update(item.id, patch)
        patch.confirm = [1, 2, 0]
        let updated = try await store.update(item.id, patch)
        #expect(updated.confirmedParts == [0, 1, 2, 3])
    }

    @Test("stop keeps the reason, the regia's code and its sentence; the next transition clears them")
    func stopReason() async throws {
        let store = try memoryStore()
        let item = try await store.enqueue(video)
        var patch = TransferPatch()
        patch.stopMessage = "In regia non c'è una serata aperta."
        patch.stopCode = .noEventOpen
        let stopped = try await store.update(item.id, event: .stop(.noEventOpen), patch)
        #expect(stopped.state == .stopped)
        #expect(stopped.stopReason == .noEventOpen)
        #expect(stopped.stopText == "In regia non c'è una serata aperta.")
        #expect(stopped.stopCode == .noEventOpen)
        let back = try await store.update(item.id, event: .reprepare)
        #expect(back.stopReason == nil && back.stopMessage == nil && back.stopText == nil && back.stopCode == nil)
    }

    @Test("a stop without a code does not keep the one before; a code this build does not know is kept as it came")
    func stopCodes() async throws {
        let store = try memoryStore()
        let item = try await store.enqueue(video)
        var patch = TransferPatch()
        patch.stopCode = .unknown("added_later")
        let unknown = try await store.update(item.id, event: .stop(.refused), patch)
        #expect(unknown.stopCode == .unknown("added_later"))
        #expect(try await store.update(item.id).stopCode == .unknown("added_later"), "no transition: kept")
        #expect(try await store.update(item.id, event: .stop(.regiaUnreachable)).stopCode == nil)
    }

    @Test("going back to «da preparare» forgets the old hashes and confirmations")
    func reprepareResets() async throws {
        let store = try memoryStore()
        let item = try await store.enqueue(video)
        try await store.update(item.id, event: .startPreparation)
        var patch = TransferPatch()
        patch.size = 100
        patch.sha256 = String(repeating: "a", count: 64)
        patch.partHashes = ["x"]
        patch.confirmedParts = [0]
        let queued = try await store.update(item.id, event: .prepared, patch)
        #expect(queued.preparedAt != nil)
        let again = try await store.update(item.id, event: .reprepare)
        #expect(again.size == nil && again.sha256 == nil && again.partHashes.isEmpty && again.confirmedParts.isEmpty)
        #expect(again.preparedAt == nil)
    }

    @Test("everything survives a relaunch (a new container on the same file)")
    func onDiskRoundTrip() async throws {
        let folder = TemporaryFolder()
        let url = folder.url.appendingPathComponent("queue.store")
        let id: UUID
        do {
            let store = TransferStore(modelContainer: try TransferStore.makeContainer(url: url))
            let item = try await store.enqueue(video, partSize: 16 * mib)
            id = item.id
            try await store.update(id, event: .startPreparation)
            var patch = TransferPatch()
            patch.size = 40 * mib
            patch.sha256 = String(repeating: "b", count: 64)
            patch.partHashes = ["h0", "h1", "h2"]
            try await store.update(id, event: .prepared, patch)
            patch = TransferPatch()
            patch.uploadID = "3uLvTqFU_bQV6zczkl_1EQ"
            patch.eventID = "evt_1"
            patch.confirmedParts = [1]
            try await store.update(id, event: .uploadOpened, patch)
        }
        let reopened = TransferStore(modelContainer: try TransferStore.makeContainer(url: url))
        let item = try #require(try await reopened.item(id))
        #expect(item.state == .sending)
        #expect(item.partSize == 16 * mib)
        #expect(item.size == 40 * mib)
        #expect(item.partHashes == ["h0", "h1", "h2"])
        #expect(item.uploadID == "3uLvTqFU_bQV6zczkl_1EQ")
        #expect(item.eventID == "evt_1")
        #expect(item.confirmedParts == [1])
        #expect(item.missingParts == [0, 2])
        #expect(item.plan?.partCount == 3)
        #expect(try await reopened.item(uploadID: "3uLvTqFU_bQV6zczkl_1EQ")?.id == id)
        #expect(try await reopened.items(in: [.sending]).map(\.id) == [id])
    }

    @Test("progress counts confirmed bytes")
    func progress() async throws {
        let store = try memoryStore()
        let item = try await store.enqueue(video, partSize: 10)
        try await store.update(item.id, event: .startPreparation)
        var patch = TransferPatch()
        patch.size = 25
        patch.confirmedParts = [2]
        let updated = try await store.update(item.id, event: .prepared, patch)
        #expect(updated.progress == 5.0 / 25.0)
    }

    @Test("only final items can be removed from the list")
    func remove() async throws {
        let store = try memoryStore()
        let item = try await store.enqueue(video)
        await #expect(throws: TransferStoreError.self) { try await store.remove(item.id) }
        try await store.update(item.id, event: .cancel)
        try await store.remove(item.id)
        #expect(try await store.items().isEmpty)
    }
}
