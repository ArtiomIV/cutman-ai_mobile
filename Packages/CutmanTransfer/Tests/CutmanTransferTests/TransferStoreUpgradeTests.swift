import CutmanProtocol
import Foundation
import SwiftData
import Testing

@testable import CutmanTransfer

/// The queue as the version before `stopCodeRaw` saved it: the same entity
/// name, the same attributes, the new one missing. Never change it: it stands
/// for the stores already on the phones.
enum BeforeStopCode {
    @Model
    final class TransferRecord {
        @Attribute(.unique) var id: UUID
        var recordingID: String
        var assetID: String
        var originalName: String
        var creationDate: Date?
        var expectedSize: Int64?
        var automatic: Bool

        var stateRaw: String
        var stopReasonRaw: String?
        var stopMessage: String?

        var size: Int64?
        var sha256: String?
        var partSize: Int64
        var partHashes: [String]

        var uploadID: String?
        var eventID: String?
        var uploadEpoch: Int = 0
        var confirmedParts: [Int]
        var alreadyReceived: Bool

        var createdAt: Date
        var updatedAt: Date
        var preparedAt: Date?
        var deliveredAt: Date?

        init(_ saved: SavedTransfer) {
            id = saved.id
            recordingID = saved.recordingID
            assetID = saved.assetID
            originalName = saved.originalName
            creationDate = saved.creationDate
            expectedSize = saved.expectedSize
            automatic = saved.automatic
            stateRaw = saved.state.rawValue
            stopReasonRaw = saved.stopReason?.rawValue
            stopMessage = saved.stopMessage
            size = saved.size
            sha256 = saved.sha256
            partSize = saved.partSize
            partHashes = saved.partHashes
            uploadID = saved.uploadID
            eventID = saved.eventID
            uploadEpoch = saved.uploadEpoch
            confirmedParts = saved.confirmedParts
            alreadyReceived = saved.alreadyReceived
            createdAt = saved.createdAt
            updatedAt = saved.updatedAt
            preparedAt = saved.preparedAt
            deliveredAt = saved.deliveredAt
        }
    }
}

/// Every field an item had before the code, to compare the two versions whole.
struct SavedTransfer: Equatable {
    var id = UUID()
    var recordingID: String
    var assetID = "ABCD-1234/L0/001"
    var originalName = "IMG_0412.MOV"
    var creationDate: Date? = Date(timeIntervalSince1970: 1_800_000_000)
    var expectedSize: Int64? = 123_456
    var automatic = true
    var state: TransferState
    var stopReason: StopReason?
    var stopMessage: String?
    var size: Int64?
    var sha256: String?
    var partSize: Int64 = 16 * mib
    var partHashes: [String] = []
    var uploadID: String?
    var eventID: String?
    var uploadEpoch = 0
    var confirmedParts: [Int] = []
    var alreadyReceived = false
    var createdAt: Date
    var updatedAt = Date(timeIntervalSince1970: 1_800_000_900)
    var preparedAt: Date?
    var deliveredAt: Date?

    init(_ recordingID: String, _ state: TransferState, at second: Double) {
        self.recordingID = recordingID
        self.state = state
        createdAt = Date(timeIntervalSince1970: 1_800_000_100 + second)
    }

    init(_ item: TransferItem) {
        id = item.id
        recordingID = item.recordingID
        assetID = item.assetID
        originalName = item.originalName
        creationDate = item.creationDate
        expectedSize = item.expectedSize
        automatic = item.automatic
        state = item.state
        stopReason = item.stopReason
        stopMessage = item.stopMessage
        size = item.size
        sha256 = item.sha256
        partSize = item.partSize
        partHashes = item.partHashes
        uploadID = item.uploadID
        eventID = item.eventID
        uploadEpoch = item.uploadEpoch
        confirmedParts = item.confirmedParts
        alreadyReceived = item.alreadyReceived
        createdAt = item.createdAt
        updatedAt = item.updatedAt
        preparedAt = item.preparedAt
        deliveredAt = item.deliveredAt
    }
}

@Suite("A queue saved by the version before the regia's code")
struct TransferStoreUpgradeTests {
    /// One item per state, with every optional field filled somewhere.
    private static func queue() -> [SavedTransfer] {
        var waiting = SavedTransfer("pk1-waiting", .toPrepare, at: 0)
        waiting.creationDate = nil
        waiting.expectedSize = nil
        waiting.automatic = false

        var queued = SavedTransfer("pk1-queued", .queued, at: 1)
        queued.size = 40 * mib
        queued.sha256 = String(repeating: "b", count: 64)
        queued.partHashes = ["h0", "h1", "h2"]
        queued.preparedAt = Date(timeIntervalSince1970: 1_800_000_500)

        var sending = queued
        sending.id = UUID()
        sending.recordingID = "pk1-sending"
        sending.state = .sending
        sending.createdAt = Date(timeIntervalSince1970: 1_800_000_102)
        sending.uploadID = "3uLvTqFU_bQV6zczkl_1EQ"
        sending.eventID = "evt_1"
        sending.uploadEpoch = 4
        sending.confirmedParts = [0, 2]

        var refused = queued
        refused.id = UUID()
        refused.recordingID = "pk1-refused"
        refused.state = .stopped
        refused.createdAt = Date(timeIntervalSince1970: 1_800_000_103)
        refused.stopReason = .refused
        refused.stopMessage = "Richiesta non valida: aggiorna l'app."

        var unreachable = SavedTransfer("pk1-unreachable", .stopped, at: 4)
        unreachable.stopReason = .regiaUnreachable

        var delivered = sending
        delivered.id = UUID()
        delivered.recordingID = "pk1-delivered"
        delivered.state = .delivered
        delivered.createdAt = Date(timeIntervalSince1970: 1_800_000_105)
        delivered.confirmedParts = [0, 1, 2]
        delivered.alreadyReceived = true
        delivered.deliveredAt = Date(timeIntervalSince1970: 1_800_000_800)

        return [waiting, queued, sending, refused, unreachable, delivered, SavedTransfer("pk1-cancelled", .cancelled, at: 6)]
    }

    /// Writes the old store and lets go of it, as an app that was closed.
    private static func write(_ queue: [SavedTransfer], at url: URL) throws {
        try autoreleasepool {
            let container = try TransferStore.makeContainer(
                of: BeforeStopCode.TransferRecord.self, ModelConfiguration(url: url))
            let context = ModelContext(container)
            for saved in queue { context.insert(BeforeStopCode.TransferRecord(saved)) }
            try context.save()
        }
    }

    /// `Fixtures/queue-5691606`: written on the iPhone simulator by the code
    /// of commit 5691606, the build in use when `stopCodeRaw` came, with one
    /// item per state. `queue.txt` is what that build read back from it.
    /// `killed/` is the same queue taken while the app still had it open: the
    /// last changes are only in SQLite's journal, as after iOS killed it.
    @Test("a store written by the build before opens, whole", arguments: ["", "killed"])
    func realStore(variant: String) async throws {
        let written = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/queue-5691606")
        let folder = TemporaryFolder()
        let from = written.appendingPathComponent(variant)
        for name in try FileManager.default.contentsOfDirectory(atPath: from.path) where name.hasPrefix("queue.store") {
            try FileManager.default.copyItem(
                at: from.appendingPathComponent(name), to: folder.url.appendingPathComponent(name))
        }
        let expected = try String(contentsOf: written.appendingPathComponent("queue.txt"), encoding: .utf8)

        let url = folder.url.appendingPathComponent("queue.store")
        for launch in 1...2 {
            let store = TransferStore(modelContainer: try TransferStore.makeContainer(url: url))
            let items = try await store.items()
            #expect(items.count == 9, "launch \(launch)")
            #expect(Self.lines(items) == expected, "launch \(launch)")
            #expect(items.allSatisfy { $0.stopCode == nil })
        }
    }

    /// Every field but the new one, as the old build wrote `queue.txt`.
    private static func lines(_ items: [TransferItem]) -> String {
        items.map { item in
            Mirror(reflecting: item).children.filter { $0.label != "stopCode" }.map { child in
                let field = Mirror(reflecting: child.value)
                let value: Any? = field.displayStyle == .optional ? field.children.first?.value : child.value
                let text =
                    switch value {
                    case nil: "nil"
                    case let date as Date: "date \(date.timeIntervalSince1970)"
                    case let some?: "\(some)"
                    }
                return "\(child.label ?? "?") = \(text)"
            }.joined(separator: "\n")
        }.joined(separator: "\n\n") + "\n"
    }

    /// If these differ, SwiftData would read the old store as another table,
    /// and the test below would prove nothing.
    @Test("the old record is the same table, without the new column")
    func onlyTheCodeIsNew() throws {
        let before = try #require(Schema([BeforeStopCode.TransferRecord.self]).entities.first)
        let now = try #require(Schema([TransferRecord.self]).entities.first)
        #expect(before.name == now.name)
        let added = Set(now.attributesByName.keys).subtracting(before.attributesByName.keys)
        #expect(added == ["stopCodeRaw"])
        #expect(Set(before.attributesByName.keys).isSubset(of: now.attributesByName.keys))
        #expect(now.attributesByName["stopCodeRaw"]?.isOptional == true, "no value needed for the old items")
    }

    @Test("it opens, and nothing in the queue is lost or changed")
    func nothingIsLost() async throws {
        let folder = TemporaryFolder()
        let url = folder.url.appendingPathComponent("queue.store")
        let queue = Self.queue()
        try Self.write(queue, at: url)

        let store = TransferStore(modelContainer: try TransferStore.makeContainer(url: url))
        let items = try await store.items()
        #expect(items.map(SavedTransfer.init) == queue)
        #expect(items.allSatisfy { $0.stopCode == nil }, "no code is made up for an old item")
        // The video is still recognised: not queued a second time.
        let again = NewTransfer(
            recordingID: "pk1-refused", assetID: "x", originalName: "x.MOV", creationDate: nil, expectedSize: nil,
            automatic: true)
        #expect(try await store.enqueue(again).id == queue[3].id)
        #expect(try await store.items().count == queue.count)
    }

    @Test("the old items go on, and a new stop keeps its code, after another launch too")
    func goesOn() async throws {
        let folder = TemporaryFolder()
        let url = folder.url.appendingPathComponent("queue.store")
        let queue = Self.queue()
        try Self.write(queue, at: url)
        let (refused, sending) = (queue[3].id, queue[2].id)
        do {
            let store = TransferStore(modelContainer: try TransferStore.makeContainer(url: url))
            #expect(try await store.update(refused, event: .reprepare).state == .toPrepare)
            var patch = TransferPatch()
            patch.stopMessage = "Richiesta non valida: aggiorna l'app."
            patch.stopCode = .validationError
            try await store.update(sending, event: .stop(.refused), patch)
        }
        let reopened = TransferStore(modelContainer: try TransferStore.makeContainer(url: url))
        let stopped = try #require(try await reopened.item(sending))
        #expect(stopped.state == .stopped && stopped.stopReason == .refused)
        #expect(stopped.stopCode == .validationError)
        #expect(stopped.stopMessage == "Richiesta non valida: aggiorna l'app.")
        #expect(try await reopened.item(refused)?.state == .toPrepare)
        #expect(try await reopened.items().count == queue.count)
    }
}
