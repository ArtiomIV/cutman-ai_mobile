import CutmanProtocol
import CutmanTransfer
import Foundation

/// The library, as the screens need it. The app implements it over PhotoKit
/// (CutmanLibrary); tests and fixtures with fakes. This package never sees
/// PhotoKit.
public protocol VideoSource: Sendable {
    func access() -> LibraryAccess
    /// Shows the system prompt when never asked; else the current access.
    func requestAccess() async -> LibraryAccess
    /// The queue entry of a picked video; `nil` when it cannot be read.
    func transfer(forLocalIdentifier id: String, automatic: Bool) -> NewTransfer?
    /// The copy of a Log, which never goes to the regia. `transfer` then gives
    /// the Standard of the same recording, to be picked instead, if there is one.
    func isOriginal(localIdentifier id: String) -> Bool
    /// The bytes of a queued video; `nil` when it is gone.
    func chunkSource(for item: TransferItem) -> (any ChunkSource)?
    /// The videos recorded from `since` on, as they appear while the app is
    /// open (ARCHITETTURA § 5.3). Ends when the consumer stops.
    func newRecordings(since: Date) -> AsyncStream<NewTransfer>
    /// Every video in the library recorded from `since` on, now (one look:
    /// the catch-up at every wake, T16.13).
    func recordings(since: Date) -> [NewTransfer]
}

extension VideoSource {
    public func isOriginal(localIdentifier id: String) -> Bool { false }
}

/// The library access, as CutmanLibrary's `LibraryAuthorization` says it.
public enum LibraryAccess: String, Sendable, Hashable {
    case notDetermined
    /// Denied or restricted: only Settings can change it.
    case denied
    /// Only picked videos: new recordings stay invisible.
    case limited
    case full
}

/// What the screens ask of the queue. The live one is the
/// `TransferCoordinator` of the paired regia; without a pairing videos can
/// still be chosen (they wait), but nothing travels.
public protocol QueueEngine: Sendable {
    /// At launch and after pairing: connects the transport, resumes uploads
    /// a quit interrupted.
    func start() async
    /// Back in the foreground: asks the regia again about uploads in flight.
    func foreground() async
    /// One pass: prepares a few videos and sends the queued ones.
    func runOnce(source: any VideoSource) async
    /// Waits that may have cleared (evening opened, phone added…).
    func retryWaiting() async
    /// A background wake: the uploads «in invio» with nothing travelling
    /// are asked about, resent, and followed to «consegnato», within `limit`.
    func catchUpSending(within limit: Duration) async
    /// In the foreground, on a timer: an upload «in invio» that nothing
    /// follows any more is asked about (scheduled; returns at once).
    func followIdleSending() async
    func enqueue(_ new: NewTransfer) async throws -> TransferItem
    /// «Riprova», and the item is sent at once when it can be.
    func retry(_ id: UUID) async throws -> TransferItem
    /// «Manda in questa serata».
    func resendHere(_ id: UUID) async throws -> TransferItem
    /// Cancels a live item (on the regia too when an upload is open), and
    /// says what the regia did.
    func cancel(_ id: UUID) async throws -> CancelOutcome
    /// Cancels a live item without asking the regia (no wait for the
    /// network): what travels is stopped, an open upload comes back as
    /// `notReached`. May be called before `start`.
    func cancelOnPhone(_ id: UUID) async throws -> CancelOutcome
    /// Ends this queue for good (its pairing is replaced or gone): nothing
    /// more is sent, no scheduled step runs, no late answer is written.
    func shutdown() async
}

/// Why an action was refused before reaching the queue.
public enum QueueActionError: Error, Sendable, Equatable {
    /// Nothing can travel without a regia.
    case notPaired
}

/// The paired queue: every call goes to the `TransferCoordinator`.
public struct CoordinatorEngine: QueueEngine {
    public let coordinator: TransferCoordinator

    public init(coordinator: TransferCoordinator) {
        self.coordinator = coordinator
    }

    public func start() async {
        await coordinator.attach()
        try? await coordinator.resumeAfterLaunch()
    }

    public func foreground() async {
        try? await coordinator.resumeAfterLaunch()
    }

    /// Also waits for a pass already running (another caller's: the loop's
    /// when the user left the app in the middle of it), so the background
    /// time given for this call covers it.
    public func runOnce(source: any VideoSource) async {
        try? await coordinator.runOnce { item in source.chunkSource(for: item) }
        await coordinator.waitForPass()
    }

    public func retryWaiting() async {
        try? await coordinator.retryWaiting()
    }

    public func catchUpSending(within limit: Duration) async {
        await coordinator.catchUpSending(within: limit)
    }

    public func followIdleSending() async {
        await coordinator.followIdleSending()
    }

    public func enqueue(_ new: NewTransfer) async throws -> TransferItem {
        try await coordinator.enqueue(new)
    }

    public func retry(_ id: UUID) async throws -> TransferItem {
        let item = try await coordinator.retry(id)
        guard item.state == .queued else { return item }
        return try await coordinator.send(id)
    }

    public func resendHere(_ id: UUID) async throws -> TransferItem {
        try await coordinator.resendInCurrentEvening(id)
    }

    public func cancel(_ id: UUID) async throws -> CancelOutcome {
        try await coordinator.cancelReporting(id)
    }

    public func cancelOnPhone(_ id: UUID) async throws -> CancelOutcome {
        try await coordinator.cancelOnPhone(id)
    }

    public func shutdown() async {
        await coordinator.shutdown()
    }
}

/// The queue without a regia: videos are chosen and wait «in coda»; nothing
/// is prepared or sent, and «Riprova» says to pair first.
public struct OfflineEngine: QueueEngine {
    public let store: TransferStore
    public let staging: StagingArea

    public init(store: TransferStore, staging: StagingArea) {
        self.store = store
        self.staging = staging
    }

    public func start() async {}
    public func foreground() async {}
    public func runOnce(source: any VideoSource) async {}
    public func retryWaiting() async {}
    public func catchUpSending(within limit: Duration) async {}
    public func followIdleSending() async {}
    public func shutdown() async {}

    public func enqueue(_ new: NewTransfer) async throws -> TransferItem {
        let item = try await store.enqueue(new)
        if item.state == .toPrepare,
            let refusal = UploadRules.refusal(originalName: item.originalName, size: item.expectedSize)
        {
            return try await store.update(item.id, event: .stop(refusal))
        }
        return item
    }

    public func retry(_ id: UUID) async throws -> TransferItem {
        throw QueueActionError.notPaired
    }

    public func resendHere(_ id: UUID) async throws -> TransferItem {
        throw QueueActionError.notPaired
    }

    public func cancelOnPhone(_ id: UUID) async throws -> CancelOutcome {
        try await cancel(id)
    }

    /// Only on the phone: without a session the regia cannot be told now;
    /// an open upload comes back as `notReached` (to tell it later).
    public func cancel(_ id: UUID) async throws -> CancelOutcome {
        guard let before = try await store.item(id) else { throw TransferStoreError.notFound(id) }
        if before.state.isFinal {
            return CancelOutcome(item: before, regia: before.state == .delivered ? .alreadyDelivered : .nothingOpen)
        }
        staging.removeAll(for: id)
        var patch = TransferPatch()
        patch.uploadID = .some(nil)
        patch.eventID = .some(nil)
        let item = try await store.update(id, event: .cancel, patch)
        return CancelOutcome(item: item, regia: before.uploadID.map { .notReached(uploadID: $0) } ?? .nothingOpen)
    }
}

/// The session with the paired regia, as the screens use it. `SessionClient`
/// is the live one. Every member is a requirement (no defaults): a default
/// in an extension silently wins over a conformer's own method in some
/// calls, and a session that is not closed keeps talking to the old regia.
public protocol RegiaStatusSource: Sendable {
    func me() async throws(MobileAPIError) -> MeOut
    /// `DELETE /uploads/{id}` (a cancel the regia could not be told before).
    func cancelUpload(uploadID: String) async throws(MobileAPIError) -> UploadCancelled
    /// `DELETE /me` (PROTOCOL.md § 11): «Scollega» tells the regia, with
    /// the session still held in memory.
    func unpair() async throws(MobileAPIError) -> Unpaired
    /// Ends the session for good: nothing more is sent, the store untouched.
    func close() async
    /// Keeps the session in memory but stops it reading or writing its token
    /// in the store («Scollega» wipes the store first, then cancels).
    func detachStore() async
}

extension SessionClient: RegiaStatusSource {}

/// Everything that exists only while paired: the session and the queue
/// working against that regia.
public struct PairedRuntime: Sendable {
    public let regia: any RegiaStatusSource
    public let engine: any QueueEngine

    public init(regia: any RegiaStatusSource, engine: any QueueEngine) {
        self.regia = regia
        self.engine = engine
    }

    /// Ends this runtime for good: the queue first (nothing more sent), then
    /// the session.
    public func shutdown() async {
        await engine.shutdown()
        await regia.close()
    }
}
