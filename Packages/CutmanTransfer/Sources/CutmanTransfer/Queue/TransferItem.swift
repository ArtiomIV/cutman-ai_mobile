import CutmanProtocol
import Foundation
import SwiftData

/// One video of the queue as SwiftData keeps it. Only `TransferStore`
/// touches it; everyone else sees `TransferItem` snapshots.
///
/// The upload token is NOT here: it lives in the Keychain (`SecretStore`,
/// CLAUDE.md rule 6). Nothing here is secret: the PhotoKit identifier stays
/// on the phone and the regia only ever sees `recordingID`.
@Model
final class TransferRecord {
    @Attribute(.unique) var id: UUID
    /// The id sent to the regia (stable per recording, see CutmanLibrary).
    var recordingID: String
    /// The source's own id (PhotoKit `localIdentifier`): never sent.
    var assetID: String
    var originalName: String
    var creationDate: Date?
    /// The size the source announced (informational; the counted size wins).
    var expectedSize: Int64?
    /// Queued by «Invio automatico» rather than chosen by hand.
    var automatic: Bool

    var stateRaw: String
    var stopReasonRaw: String?
    /// The regia's Italian sentence for the stop, when it gave one.
    var stopMessage: String?
    /// The regia's code for the stop (`APIErrorCode.rawValue`), when it gave
    /// one: the screen makes its sentence from it, in the phone's language.
    /// Optional, with no value in a store written before it existed: SwiftData
    /// adds the column by itself (`TransferStoreUpgradeTests`).
    var stopCodeRaw: String?

    // Preparation (one pass over the source).
    var size: Int64?
    var sha256: String?
    var partSize: Int64
    var partHashes: [String]

    // Upload on the regia.
    var uploadID: String?
    var eventID: String?
    /// Bumped at every (re)opening of the upload, even when the regia gives
    /// back the same `uploadID`: a part event or answer of an earlier opening
    /// carries an older epoch and is ignored.
    var uploadEpoch: Int = 0
    /// Parts the regia confirmed (zero-based, ascending, no repeats).
    var confirmedParts: [Int]
    /// Delivered at the open: the regia already had it («già ricevuto»).
    var alreadyReceived: Bool

    var createdAt: Date
    var updatedAt: Date
    var preparedAt: Date?
    var deliveredAt: Date?

    init(
        id: UUID, recordingID: String, assetID: String, originalName: String, creationDate: Date?,
        expectedSize: Int64?, automatic: Bool, partSize: Int64, now: Date
    ) {
        self.id = id
        self.recordingID = recordingID
        self.assetID = assetID
        self.originalName = originalName
        self.creationDate = creationDate
        self.expectedSize = expectedSize
        self.automatic = automatic
        self.stateRaw = TransferState.toPrepare.rawValue
        self.stopReasonRaw = nil
        self.stopMessage = nil
        self.stopCodeRaw = nil
        self.size = nil
        self.sha256 = nil
        self.partSize = partSize
        self.partHashes = []
        self.uploadID = nil
        self.eventID = nil
        self.uploadEpoch = 0
        self.confirmedParts = []
        self.alreadyReceived = false
        self.createdAt = now
        self.updatedAt = now
        self.preparedAt = nil
        self.deliveredAt = nil
    }
}

/// A video to put in the queue.
public struct NewTransfer: Sendable, Hashable {
    public var recordingID: String
    public var assetID: String
    public var originalName: String
    public var creationDate: Date?
    public var expectedSize: Int64?
    public var automatic: Bool

    public init(
        recordingID: String, assetID: String, originalName: String, creationDate: Date?, expectedSize: Int64?,
        automatic: Bool
    ) {
        self.recordingID = recordingID
        self.assetID = assetID
        self.originalName = originalName
        self.creationDate = creationDate
        self.expectedSize = expectedSize
        self.automatic = automatic
    }
}

/// A read-only copy of one queued video, safe to pass between tasks.
public struct TransferItem: Sendable, Hashable, Identifiable {
    public let id: UUID
    public let recordingID: String
    public let assetID: String
    public let originalName: String
    public let creationDate: Date?
    public let expectedSize: Int64?
    public let automatic: Bool
    public let state: TransferState
    /// Set only when `state == .stopped`.
    public let stopReason: StopReason?
    public let stopMessage: String?
    /// The regia's code for the stop; `nil` when it gave none, and for an
    /// item stopped before the code was saved.
    public let stopCode: APIErrorCode?
    public let size: Int64?
    public let sha256: String?
    public let partSize: Int64
    public let partHashes: [String]
    public let uploadID: String?
    public let eventID: String?
    /// The opening of `uploadID` the item is on (see `TransferRecord.uploadEpoch`).
    public let uploadEpoch: Int
    public let confirmedParts: [Int]
    public let alreadyReceived: Bool
    public let createdAt: Date
    public let updatedAt: Date
    public let preparedAt: Date?
    public let deliveredAt: Date?

    init(_ record: TransferRecord) {
        id = record.id
        recordingID = record.recordingID
        assetID = record.assetID
        originalName = record.originalName
        creationDate = record.creationDate
        expectedSize = record.expectedSize
        automatic = record.automatic
        // An unknown raw value (a newer build's store) reads as stopped/refused
        // rather than crashing.
        state = TransferState(rawValue: record.stateRaw) ?? .stopped
        stopReason = record.stopReasonRaw.map { StopReason(rawValue: $0) ?? .refused }
        stopMessage = record.stopMessage
        stopCode = record.stopCodeRaw.map { APIErrorCode(rawValue: $0) }
        size = record.size
        sha256 = record.sha256
        partSize = record.partSize
        partHashes = record.partHashes
        uploadID = record.uploadID
        eventID = record.eventID
        uploadEpoch = record.uploadEpoch
        confirmedParts = record.confirmedParts
        alreadyReceived = record.alreadyReceived
        createdAt = record.createdAt
        updatedAt = record.updatedAt
        preparedAt = record.preparedAt
        deliveredAt = record.deliveredAt
    }

    /// The part plan once the parts are written.
    public var plan: PartPlan? {
        guard let size else { return nil }
        return try? PartPlan(fileSize: size, partSize: partSize)
    }

    /// Parts the regia has not confirmed yet, ascending.
    public var missingParts: [Int] {
        guard let plan else { return [] }
        let confirmed = Set(confirmedParts)
        return (0..<plan.partCount).filter { !confirmed.contains($0) }
    }

    /// Confirmed bytes over the total (0...1), for the progress bar.
    public var progress: Double {
        guard let plan, plan.fileSize > 0 else { return state == .delivered ? 1 : 0 }
        if state == .delivered { return 1 }
        let sent = confirmedParts.compactMap { plan.length(ofPart: $0) }.reduce(0, +)
        return Double(sent) / Double(plan.fileSize)
    }

    /// What to show for the stop: the regia's sentence when it gave one.
    public var stopText: String? {
        guard state == .stopped else { return nil }
        return stopMessage ?? stopReason?.label
    }
}
