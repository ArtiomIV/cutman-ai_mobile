import CutmanProtocol
import Foundation

/// One part to send: `PUT /uploads/{uploadID}/parts/{index}` with the file's
/// bytes as the body (`Content-Length` = `length`, `X-Part-SHA256` = `sha256`).
/// `itemID` and `epoch` say which item and which opening of the upload sent
/// it: they come back in the event, so a late event is recognised.
public struct PartUpload: Sendable, Hashable {
    public let itemID: UUID
    public let epoch: Int
    public let uploadID: String
    public let index: Int
    public let fileURL: URL
    public let length: Int64
    public let sha256: String

    public init(itemID: UUID, epoch: Int, uploadID: String, index: Int, fileURL: URL, length: Int64, sha256: String) {
        self.itemID = itemID
        self.epoch = epoch
        self.uploadID = uploadID
        self.index = index
        self.fileURL = fileURL
        self.length = length
        self.sha256 = sha256
    }
}

/// How a part ended, as the transport saw it.
public enum PartFailure: Error, Sendable, Equatable {
    /// The regia answered with an error (`checksum_mismatch`, `upload_closed`, …).
    case api(APIError)
    /// No usable answer (network, timeout, task cancelled by iOS).
    case transport(URLError.Code)
    /// The server's key is not the pinned one.
    case serverIdentityMismatch
    /// A 2xx answer that is not `PartReceived`.
    case invalidResponse
    /// The part file could not be read.
    case fileUnreadable
}

/// The end of one part's request. Events are HINTS: `GET /uploads/{id}` is
/// the truth, and the queue asks it whenever an event leaves a doubt.
public struct PartEvent: Sendable, Equatable {
    public let itemID: UUID
    public let epoch: Int
    public let uploadID: String
    public let index: Int
    public let result: Result<PartReceived, PartFailure>

    public init(itemID: UUID, epoch: Int, uploadID: String, index: Int, result: Result<PartReceived, PartFailure>) {
        self.itemID = itemID
        self.epoch = epoch
        self.uploadID = uploadID
        self.index = index
        self.result = result
    }

    /// The end of `part`'s request.
    public init(part: PartUpload, result: Result<PartReceived, PartFailure>) {
        self.init(itemID: part.itemID, epoch: part.epoch, uploadID: part.uploadID, index: part.index, result: result)
    }
}

/// Receives the events of a transport. `TransferCoordinator` is the one in the app.
public protocol PartEventSink: AnyObject, Sendable {
    func handle(_ event: PartEvent) async
}

/// Moves part files to the regia. The seam between the queue and iOS's
/// background `URLSession` (ARCHITETTURA § 5.1-5.2), which waits for the M0
/// test on a real iPhone:
///
/// - `start` hands over ALL the parts of an upload at once and returns at
///   once: iOS delays background tasks that are started one after the other.
/// - Completions arrive later, possibly in a relaunched process that never
///   called `start` (iOS wakes the app for its background session): so they
///   are events carrying the part's item, epoch, upload id and index, sent to
///   the sink, not return values. (The background transport will keep item
///   and epoch in the task's description.)
/// - `inFlight` tells what is still queued in the transport (for the
///   background session: `getAllTasks`), so a relaunch does not queue a part
///   twice. After a forced quit iOS drops every task: `inFlight` is empty and
///   the queue resends what `GET /uploads/{id}` says is missing.
/// - The transport never deletes part files and never decides that a video is
///   delivered: the queue does both, after the regia's answer.
/// - The queue awaits `start`, `inFlight` and `cancel` while it holds an
///   item's lane. They must return without waiting for the queue: never
///   await `sink.handle` inside them (it needs that same lane: deadlock).
///   Events are sent from the transport's own tasks.
/// - `start` is idempotent per (upload id, index, epoch): a part already
///   queued for that opening is not queued twice; the same part of a newer
///   opening replaces the old one (whose event is then never sent).
public protocol PartTransport: Sendable {
    /// Sets where events go (the queue calls it once, before any `start`).
    func attach(_ sink: any PartEventSink) async
    /// Queues every part at once, authenticated with the upload token.
    func start(_ parts: [PartUpload], token: Secret) async
    /// Indexes of the parts of `uploadID` still queued or travelling.
    func inFlight(uploadID: String) async -> Set<Int>
    /// Cancels every part of `uploadID` still queued (no event follows).
    func cancel(uploadID: String) async
    /// Ends the transport for good (its pairing is gone): every part is
    /// cancelled, no event follows, and `start` does nothing any more.
    func invalidate() async
}
