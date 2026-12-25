import CutmanProtocol
import Foundation
import SwiftData

/// A change to the stored fields of one item. `nil` leaves a field as it is;
/// the double optionals take `.some(nil)` to clear a field.
public struct TransferPatch: Sendable {
    public var size: Int64??
    public var sha256: String??
    public var partSize: Int64?
    public var partHashes: [String]?
    public var uploadID: String??
    public var eventID: String??
    public var uploadEpoch: Int?
    /// Replaces the confirmed parts.
    public var confirmedParts: [Int]?
    /// Adds parts to the confirmed ones.
    public var confirm: [Int]?
    public var alreadyReceived: Bool?
    /// The regia's sentence for a stop (kept only while stopped).
    public var stopMessage: String??
    /// The regia's code for a stop (kept only while stopped).
    public var stopCode: APIErrorCode??

    public init() {}
}

/// Why the store refused a change. Nothing was saved.
public enum TransferStoreError: Error, Sendable, Equatable {
    case notFound(UUID)
    case illegal(IllegalTransition)
    /// The item no longer holds the upload the change was meant for.
    case staleUpload(UUID)
}

/// The persistent queue (SwiftData), one actor for every read and write.
///
/// Every change is saved before the method returns, so the caller can start
/// the side effect that depends on it (send the parts after the upload id is
/// saved, delete a part file after its confirmation is saved).
public actor TransferStore: ModelActor {
    public nonisolated let modelExecutor: any ModelExecutor
    public nonisolated let modelContainer: ModelContainer
    private let clock: @Sendable () -> Date

    public init(modelContainer: ModelContainer, clock: @escaping @Sendable () -> Date = Date.init) {
        self.modelContainer = modelContainer
        self.modelExecutor = DefaultSerialModelExecutor(modelContext: ModelContext(modelContainer))
        self.clock = clock
    }

    /// The container of the queue: on disk at `url`, or in memory (tests,
    /// previews) when `url` is `nil`.
    ///
    /// One at a time in the process: Core Data builds a shared per-entity
    /// cache while it creates the tables, without a lock, and two containers
    /// created at once crashed in it (`_generateTriggerSQL`, seen in the
    /// parallel tests: SIGSEGV / SIGABRT in `-[__NSDictionaryM setObject:forKey:]`).
    public static func makeContainer(url: URL?) throws -> ModelContainer {
        let configuration =
            if let url {
                ModelConfiguration(url: url)
            } else {
                ModelConfiguration(isStoredInMemoryOnly: true)
            }
        return try makeContainer(of: TransferRecord.self, configuration)
    }

    /// Also for the test that writes the store of an earlier version.
    static func makeContainer(of record: any PersistentModel.Type, _ configuration: ModelConfiguration) throws
        -> ModelContainer
    {
        try containerCreation.withLock { try ModelContainer(for: record, configurations: configuration) }
    }

    private static let containerCreation = NSLock()

    // MARK: - Reading

    public func item(_ id: UUID) throws -> TransferItem? {
        try record(id).map(TransferItem.init)
    }

    /// The live item (not delivered, not cancelled) holding `uploadID`: an
    /// ended item that still names the upload never hides the live one.
    public func item(uploadID: String) throws -> TransferItem? {
        let wanted: String? = uploadID
        let delivered = TransferState.delivered.rawValue
        let cancelled = TransferState.cancelled.rawValue
        var descriptor = FetchDescriptor<TransferRecord>(
            predicate: #Predicate { $0.uploadID == wanted && $0.stateRaw != delivered && $0.stateRaw != cancelled })
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first.map(TransferItem.init)
    }

    /// Every item, oldest first; only those in `states` when given.
    public func items(in states: Set<TransferState>? = nil) throws -> [TransferItem] {
        let descriptor = FetchDescriptor<TransferRecord>(sortBy: [SortDescriptor(\.createdAt), SortDescriptor(\.id)])
        let all = try modelContext.fetch(descriptor).map(TransferItem.init)
        guard let states else { return all }
        return all.filter { states.contains($0.state) }
    }

    // MARK: - Writing

    /// Puts a video in the queue, or returns the item that already holds the
    /// same recording (any state but `cancelled`): the queue never holds a
    /// recording twice. One picked by hand is no longer automatic.
    public func enqueue(_ new: NewTransfer, partSize: Int64 = PartPlan.defaultPartSize) throws -> TransferItem {
        let wanted = new.recordingID
        let cancelled = TransferState.cancelled.rawValue
        let existing = try modelContext.fetch(
            FetchDescriptor<TransferRecord>(
                predicate: #Predicate { $0.recordingID == wanted && $0.stateRaw != cancelled }))
        if let first = existing.first {
            if first.automatic, !new.automatic {
                first.automatic = false
                try modelContext.save()
            }
            return TransferItem(first)
        }
        let record = TransferRecord(
            id: UUID(), recordingID: new.recordingID, assetID: new.assetID, originalName: new.originalName,
            creationDate: new.creationDate, expectedSize: new.expectedSize, automatic: new.automatic,
            partSize: partSize, now: clock())
        modelContext.insert(record)
        try modelContext.save()
        return TransferItem(record)
    }

    /// Applies `event` (if any) through the state machine and `patch`, then
    /// saves. A refused transition changes nothing. With `ifUploadID`, the
    /// change applies only while the item still holds that upload (a late
    /// answer about an upload the item already left changes nothing).
    @discardableResult
    public func update(
        _ id: UUID, event: TransferEvent? = nil, _ patch: TransferPatch = TransferPatch(), ifUploadID: String? = nil
    ) throws -> TransferItem {
        guard let record = try record(id) else { throw TransferStoreError.notFound(id) }
        if let ifUploadID, record.uploadID != ifUploadID {
            throw TransferStoreError.staleUpload(id)
        }
        let current = TransferState(rawValue: record.stateRaw) ?? .stopped
        var next = current
        if let event {
            do {
                next = try current.applying(event)
            } catch {
                throw TransferStoreError.illegal(error)
            }
        }
        let now = clock()
        if let size = patch.size { record.size = size }
        if let sha256 = patch.sha256 { record.sha256 = sha256 }
        if let partSize = patch.partSize { record.partSize = partSize }
        if let partHashes = patch.partHashes { record.partHashes = partHashes }
        if let uploadID = patch.uploadID { record.uploadID = uploadID }
        if let eventID = patch.eventID { record.eventID = eventID }
        if let epoch = patch.uploadEpoch { record.uploadEpoch = epoch }
        if let confirmed = patch.confirmedParts { record.confirmedParts = Array(Set(confirmed)).sorted() }
        if let more = patch.confirm { record.confirmedParts = Array(Set(record.confirmedParts + more)).sorted() }
        if let alreadyReceived = patch.alreadyReceived { record.alreadyReceived = alreadyReceived }
        if let event {
            record.stateRaw = next.rawValue
            switch event {
            case .stop(let reason):
                record.stopReasonRaw = reason.rawValue
                record.stopMessage = patch.stopMessage ?? nil
                record.stopCodeRaw = (patch.stopCode ?? nil)?.rawValue
            default:
                record.stopReasonRaw = nil
                record.stopMessage = nil
                record.stopCodeRaw = nil
            }
            switch next {
            case .queued where event == .prepared:
                record.preparedAt = now
            case .delivered:
                record.deliveredAt = now
            case .toPrepare:
                // New parts will be written: the old hashes mean nothing.
                record.size = patch.size ?? nil
                record.sha256 = patch.sha256 ?? nil
                record.partHashes = []
                record.confirmedParts = []
                record.preparedAt = nil
            default:
                break
            }
        }
        record.updatedAt = now
        try modelContext.save()
        return TransferItem(record)
    }

    /// Removes an item for good (only final ones; the UI's «rimuovi dalla lista»).
    public func remove(_ id: UUID) throws {
        guard let record = try record(id) else { return }
        guard TransferState(rawValue: record.stateRaw)?.isFinal == true else {
            throw TransferStoreError.illegal(
                IllegalTransition(from: TransferState(rawValue: record.stateRaw) ?? .stopped, event: .cancel))
        }
        modelContext.delete(record)
        try modelContext.save()
    }

    private func record(_ id: UUID) throws -> TransferRecord? {
        var descriptor = FetchDescriptor<TransferRecord>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first
    }
}
