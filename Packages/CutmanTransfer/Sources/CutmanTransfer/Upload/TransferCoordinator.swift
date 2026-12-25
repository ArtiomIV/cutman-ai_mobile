import CutmanProtocol
import Foundation

/// Knobs of the queue.
public struct TransferConfiguration: Sendable {
    /// Part size of new uploads (a resumed upload imposes its own).
    public var partSize: Int64 = PartPlan.defaultPartSize
    /// Failures of one part (per upload, across its reopenings) before the
    /// item stops: so at most this many sends.
    public var maxPartAttempts = 3
    /// Wait before resending a failed part: `retryDelay * failures`.
    public var retryDelay: Duration = .seconds(2)
    /// Wait between two `GET /uploads/{id}` while the regia verifies.
    public var statusPollInterval: Duration = .seconds(2)
    /// Status checks in one go; then the item stays «in invio» and
    /// `resumeAfterLaunch` or `refresh` asks again later.
    public var maxStatusPolls = 60
    /// Items holding part files at once (ARCHITETTURA § 5.1: «prepara pochi
    /// video alla volta»).
    public var maxItemsWithParts = 2
    /// Automatic reopenings of one item's upload (stale token, upload lost by
    /// the regia) within `reopenWindow`; one more stops the item with a wait
    /// that clears by itself (`retryWaiting` tries again later).
    public var maxReopensPerWindow = 3
    public var reopenWindow: Duration = .seconds(60)
    /// Times a status check may start parts again after a part's answer said
    /// `upload_closed` (the regia contradicting itself) before the item stops
    /// with a wait that clears by itself. A confirmed part resets the count.
    public var maxClosedRechecks = 3
    /// Waits before the queue tries again by itself an item stopped
    /// «disco della regia pieno» (`507`, or a join that ran out of disk): the
    /// n-th stop in a row waits the n-th delay, the last one repeats. Gentle:
    /// the regia's operator needs time to make room.
    public var diskFullRetryDelays: [Duration] = [.seconds(30), .seconds(60), .seconds(120)]

    public init() {}
}

/// Runs the queue's later steps (resends, reopenings, status checks), each
/// in its own task: nothing in the queue waits or recurses in place. The
/// tests inject one they run by hand.
public protocol StepScheduler: Sendable {
    /// A monotonic clock (for the reopening limit).
    var uptime: Duration { get }
    /// Runs `step` once, after `delay`.
    func schedule(after delay: Duration, _ step: @escaping @Sendable () async -> Void)
}

/// The app's scheduler: a task that sleeps, then runs the step.
public struct TaskStepScheduler: StepScheduler {
    private let start: ContinuousClock.Instant

    public init() {
        start = ContinuousClock.now
    }

    public var uptime: Duration { ContinuousClock.now - start }

    public func schedule(after delay: Duration, _ step: @escaping @Sendable () async -> Void) {
        Task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            await step()
        }
    }
}

/// The local rules checked before a video is prepared, so the phone does not
/// copy a file the regia will refuse (PROTOCOL.md § 8).
public enum UploadRules {
    public static let allowedExtensions: Set<String> = ["mov", "mp4", "m4v"]

    /// The stop reason for a video the regia would refuse, or `nil`.
    public static func refusal(originalName: String, size: Int64?) -> StopReason? {
        let ext = (originalName as NSString).pathExtension.lowercased()
        if !allowedExtensions.contains(ext) { return .formatNotAllowed }
        if let size, size > PartPlan.contractMaxFileSize { return .fileTooLarge }
        return nil
    }

    /// How an error of the regia stops an item.
    public static func stopReason(for error: MobileAPIError) -> StopReason {
        switch error {
        case .transport: return .regiaUnreachable
        case .serverIdentityMismatch: return .serverIdentityChanged
        case .invalidResponse, .invalidArgument: return .refused
        case .api(let api):
            switch api.code {
            case .noEventOpen: return .noEventOpen
            case .eventChanged: return .eventChanged
            case .notAssigned: return .notAssigned
            case .fileTooLarge: return .fileTooLarge
            case .formatNotAllowed: return .formatNotAllowed
            case .diskFull: return .regiaDiskFull
            case .deviceRevoked, .deviceUnknown, .signatureInvalid: return .pairingLost
            // A session the client could not renew twice in a row, or a
            // challenge race: the next attempt opens a new one.
            case .tokenInvalid, .sessionExpired, .challengeExpired: return .regiaNotReady
            case .notImplemented, .internalError, .serverBusy: return .regiaNotReady
            // A body that stopped flowing for 30 s, or a JSON body not whole
            // 30 s after its head (PROTOCOL.md § 2): the Wi-Fi.
            case .requestTimeout: return .regiaUnreachable
            default:
                return api.statusClass == .serverError ? .regiaNotReady : .refused
            }
        }
    }

    /// What the regia said with an error, when it said something.
    static func answer(for error: MobileAPIError) -> RegiaAnswer? {
        if case .api(let api) = error { return RegiaAnswer(api) }
        return nil
    }
}

/// The regia's own words for a stop, saved with the item: the code, from
/// which the screen makes its sentence, and the Italian one it sent, for a
/// code this build does not know.
struct RegiaAnswer: Sendable, Equatable {
    let code: APIErrorCode
    let message: String

    init(code: APIErrorCode, message: String) {
        self.code = code
        self.message = message
    }

    /// `nil` when the body was not the regia's: then nothing in it is its words.
    init?(_ api: APIError) {
        guard api.bodyWasErrorShape else { return nil }
        self.init(code: api.code, message: api.message)
    }
}


/// Runs the queue: prepares the parts, opens the uploads, hands the parts to
/// the `PartTransport`, follows the regia's answers until `delivered`.
///
/// Rules (ARCHITETTURA § 5, PROTOCOL.md § 8, CLAUDE.md rule 7):
/// - a video is «consegnato» only when the regia says `delivered`;
/// - the state is saved before every side effect, so a crash at any point is
///   recovered by `resumeAfterLaunch` asking the regia what it has;
/// - a part file is deleted only after its confirmation is saved; all of them
///   when the upload ends (delivered, failed, cancelled);
/// - `no_event_open` / `not_assigned` are waits, not errors: the item stops
///   with a reason that `retryWaiting` clears by itself;
/// - `507 disk_full` (a part, an opening, or a join that ran out of room) is
///   a timed wait: the item keeps its parts and the queue tries again by
///   itself after `diskFullRetryDelays`, never sooner (`retryWaiting` skips
///   it until then); «Riprova» is the shortcut;
/// - an upload belongs to the evening it was opened in (ARCHITETTURA § 6.2):
///   if the regia has another evening open, the item stops with
///   «serata cambiata», keeps its parts and resumes when that evening is open
///   again. Never reopened in the new evening by itself: that is
///   `resendInCurrentEvening`, the videomaker's choice;
/// - a revoked phone (seen on any route) stops every item and deletes every
///   upload token (PROTOCOL.md § 6).
///
/// How it stays consistent:
/// - **One lane per item.** Everything that reads an item and then changes it
///   (send, cancel, retry, part events, status checks, resends, reopenings,
///   stops) runs in that item's lane, one at a time, network calls included.
///   Different items run side by side. A cancel asked while an opening is in
///   flight runs right after it; the opening sees it waiting, keeps no token
///   and starts nothing, and the cancel then cancels what was opened.
/// - **One epoch per opening.** Every (re)opening bumps the item's
///   `uploadEpoch`, even when the regia gives back the same upload id; parts
///   carry it and so do their events. An event of an earlier opening is
///   ignored.
/// - **Later steps are scheduled**, never awaited in place or recursed into:
///   resends, reopenings, status checks, the revocation sweep. At most one
///   status check is pending per item; automatic reopenings are limited
///   (`maxReopensPerWindow`). No step sleeps while holding a lane.
public actor TransferCoordinator: PartEventSink {
    public let store: TransferStore
    private let server: any UploadServer
    private let transport: any PartTransport
    public let staging: StagingArea
    private let tokens: UploadTokenVault
    private let freeSpace: any FreeSpaceProbe
    private let scheduler: any StepScheduler
    private let configuration: TransferConfiguration

    /// The evening of `GET /me`, until an answer says it changed.
    private var eventID: String?
    /// Items whose lane is taken, with the callers waiting for it, in order.
    private var lanes: [UUID: [CheckedContinuation<Void, Never>]] = [:]
    /// Cancels asked for and still waiting for their item's lane.
    private var cancelsWaiting: [UUID: Int] = [:]
    /// Failures of each part (kept across reopenings of the same upload).
    private var failures: [PartKey: Int] = [:]
    /// When asking the regia about an upload last failed (no answer), on
    /// the scheduler's clock: the other parts of the same burst wait for
    /// the next round instead of each waiting out its own timeout.
    private var askFailedAt: [String: (itemID: UUID, at: Duration)] = [:]
    /// Parts whose event reached `handle` and was not handled yet (it may
    /// wait for the lane): the transport no longer counts them, but they
    /// are not to be sent again.
    private var arriving: [PartKey: Int] = [:]
    /// Parts waiting out their own delay (503, 408, a checksum refusal…):
    /// their scheduled step sends them, nothing else sends them earlier.
    /// The value is the opening the step belongs to.
    private var backingOff: [PartKey: Int] = [:]
    /// Parts with a resend step scheduled and not started yet.
    private var resendPending: Set<PartKey> = []
    /// Parts whose attempts ran out for a reason that clears by itself, and
    /// that reason: the other parts go on, and the item waits with it once
    /// nothing of the upload travels any more (`stopWhenOnlyGivenUpLeft`).
    private var givenUp: [PartKey: StopReason] = [:]
    /// Uploads with an `upload_not_found` step scheduled and not run yet.
    private var lostPending: Set<String> = []
    /// Items with a status check scheduled and not started yet.
    private var pollScheduled: Set<UUID> = []
    /// Status checks left in the current run of each item.
    private var pollBudget: [UUID: Int] = [:]
    /// Items with an opening scheduled and not started yet.
    private var openScheduled: Set<UUID> = []
    /// When each item's upload was reopened by the queue (`uptime`).
    private var reopenTimes: [UUID: [Duration]] = [:]
    /// Items put back «in coda» by an automatic reopening, and the `uptime`
    /// of their scheduled opening: no other caller opens them earlier.
    private var notBefore: [UUID: Duration] = [:]
    /// Items whose part was answered `upload_closed` since their last status check.
    private var closedSeen: Set<UUID> = []
    /// Status checks that started parts again after an `upload_closed`.
    private var closedRechecks: [UUID: Int] = [:]
    /// «Disco della regia pieno» stops of each item in a row (a confirmed
    /// part or the end of the item resets it): picks the next delay.
    private var diskFullStops: [UUID: Int] = [:]
    /// The timed retry pending for each item stopped «disco della regia
    /// pieno»: its ticket (a later stop or «Riprova» makes it stale) and when
    /// it is due (`uptime`); until then `retryWaiting` leaves the item alone.
    private var diskFullWaits: [UUID: (ticket: Int, due: Duration)] = [:]
    private var diskFullTickets = 0
    private var revocationSweepScheduled = false
    /// Items whose parts are being written now, in this process.
    private var preparingNow: Set<UUID> = []
    private var passRunning = false
    private var passWaiters: [CheckedContinuation<Void, Never>] = []
    private var attached = false
    /// Shut down: the pairing this queue worked for was replaced or removed.
    private var isShutDown = false

    private struct PartKey: Hashable {
        let itemID: UUID
        let uploadID: String
        let index: Int
    }

    public init(
        store: TransferStore,
        server: any UploadServer,
        transport: any PartTransport,
        staging: StagingArea,
        tokens: UploadTokenVault,
        freeSpace: any FreeSpaceProbe = VolumeFreeSpace(),
        scheduler: any StepScheduler = TaskStepScheduler(),
        configuration: TransferConfiguration = TransferConfiguration()
    ) {
        self.store = store
        self.server = server
        self.transport = transport
        self.staging = staging
        self.tokens = tokens
        self.freeSpace = freeSpace
        self.scheduler = scheduler
        self.configuration = configuration
    }

    /// Connects the transport's events to this queue and creates the staging
    /// folder. Call once at launch, before `resumeAfterLaunch`.
    ///
    /// The app drives the queue with `runOnce` (prepare and send),
    /// `retryWaiting` (waits that may have cleared) and `refresh` /
    /// `resumeAfterLaunch` (ask the regia again), e.g. on a timer while
    /// «modalità serata» is on and when the app comes back. What follows an
    /// answer (resends, status checks) the queue schedules by itself.
    public func attach() async {
        guard !attached else { return }
        attached = true
        // The staging folder exists and is excluded from backups.
        try? staging.prepareRoot()
        await transport.attach(self)
    }

    /// Ends this queue for good (its pairing was replaced or removed): the
    /// transport is invalidated (nothing of it travels any more), scheduled
    /// steps and late events do nothing, and no stop is written for an
    /// answer that arrives afterwards. The items stay in the store as they
    /// are, for the queue of the next pairing.
    public func shutdown() async {
        guard !isShutDown else { return }
        isShutDown = true
        await transport.invalidate()
    }

    public var isShutDownForGood: Bool { isShutDown }

    // MARK: - Lanes

    /// Waits for the item's lane (first come, first served).
    private func enterLane(_ id: UUID) async {
        guard lanes[id] != nil else {
            lanes[id] = []
            return
        }
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            lanes[id, default: []].append(waiter)
        }
    }

    /// Hands the lane to the next caller waiting, or frees it.
    private func leaveLane(_ id: UUID) {
        guard var waiting = lanes[id], !waiting.isEmpty else {
            lanes[id] = nil
            return
        }
        let next = waiting.removeFirst()
        lanes[id] = waiting
        next.resume()
    }

    // MARK: - Queue

    /// Puts a video in the queue (or returns the item that already holds it).
    /// A video the regia would refuse stops at once, before any copy.
    @discardableResult
    public func enqueue(_ new: NewTransfer) async throws -> TransferItem {
        let item = try await store.enqueue(new, partSize: configuration.partSize)
        if item.state == .toPrepare, let refusal = UploadRules.refusal(originalName: item.originalName, size: item.expectedSize) {
            return try await store.update(item.id, event: .stop(refusal))
        }
        return item
    }

    /// Writes the parts of a `toPrepare` item from `source`. Returns the item
    /// as it ended (`queued`, or `stopped` with the reason).
    ///
    /// Outside the item's lane (a preparation is long and local): its state
    /// changes go through the store's state machine, so a cancel meanwhile
    /// wins and the parts written are thrown away.
    @discardableResult
    public func prepare(_ id: UUID, from source: any ChunkSource) async throws -> TransferItem {
        // Marked before the first suspension: `resumeAfterLaunch` must never
        // send back to preparation an item whose parts are being written.
        guard !preparingNow.contains(id) else {
            throw TransferStoreError.illegal(IllegalTransition(from: .preparing, event: .startPreparation))
        }
        preparingNow.insert(id)
        defer { preparingNow.remove(id) }
        guard let item = try await store.item(id) else { throw TransferStoreError.notFound(id) }
        _ = try await store.update(id, event: .startPreparation)
        do {
            // The parts an earlier attempt left count as written already.
            try SpaceCheck.check(
                fileSize: item.expectedSize, alreadyOnDisk: staging.bytesUsed(for: id), at: staging.root,
                probe: freeSpace)
        } catch {
            // Kept: «Riprova» (or the next try) goes on from those parts.
            return try await stop(id, .phoneSpaceLow)
        }
        let file: PreparedFile
        do {
            // `resume`: the parts a preparation cut short by iOS left
            // (`resumeAfterLaunch` keeps them; every other path empties the
            // folder first).
            let writer = try PartWriter(directory: staging.directory(for: id), partSize: item.partSize, resume: true)
            do {
                try await source.read { chunk in try writer.append(chunk) }
                file = try writer.finish()
            } catch {
                if Self.isInterruption(error) || Task.isCancelled {
                    // Stopped from outside (the end of a background wake,
                    // T16.13): the full parts and their journal stay, the
                    // item goes back to «da preparare»; never «originale
                    // non disponibile», never a «Riprova» needed. A cancel
                    // meanwhile wins: then the parts go.
                    do {
                        return try await store.update(id, event: .reprepare)
                    } catch {
                        writer.discard()
                        throw error
                    }
                }
                // A full disk: the writer kept its full parts (the next try
                // goes on from them); anything else starts again.
                if case PreparationError.notEnoughSpace = error {} else { writer.discard() }
                throw error
            }
        } catch {
            let reason = Self.stopReason(forPreparation: error)
            return try await stop(id, reason, cleanup: reason != .phoneSpaceLow)
        }
        if file.size > PartPlan.contractMaxFileSize {
            return try await stop(id, .fileTooLarge, cleanup: true)
        }
        var patch = TransferPatch()
        patch.size = file.size
        patch.sha256 = file.sha256
        patch.partSize = file.partSize
        patch.partHashes = file.parts.map(\.sha256)
        let prepared: TransferItem
        do {
            prepared = try await store.update(id, event: .prepared, patch)
        } catch {
            // Cancelled while the parts were being written.
            staging.removeAll(for: id)
            throw error
        }
        // Saved: the journal is no longer needed (until now a relaunch
        // would have kept the parts).
        PartWriter.forgetJournal(in: staging.directory(for: id))
        return prepared
    }

    /// Opens (or resumes) the upload of a `queued` item and starts the parts
    /// the regia is missing. A call that waited for another one and finds the
    /// upload already open returns the item as it is.
    @discardableResult
    public func send(_ id: UUID) async throws -> TransferItem {
        await enterLane(id)
        defer { leaveLane(id) }
        guard let item = try await store.item(id) else { throw TransferStoreError.notFound(id) }
        if item.state == .sending || isShutDown { return item }
        if item.state == .queued, let until = notBefore[id], scheduler.uptime < until {
            // Reopened by the queue: its scheduled step opens it, not earlier.
            return item
        }
        return try await openUpload(item)
    }

    /// Cancels asked for `id` and still waiting for its lane (for the tests).
    func cancelsWaitingCount(_ id: UUID) -> Int {
        cancelsWaiting[id] ?? 0
    }

    /// Callers waiting for `id`'s lane, the holder not counted (for the tests).
    func laneWaiters(_ id: UUID) -> Int {
        lanes[id]?.count ?? 0
    }

    /// Cancels an item: on the regia too when an upload is open. A video the
    /// regia already delivered stays «consegnato». Waits for whatever the
    /// item is doing (e.g. an opening in flight) and runs right after it.
    @discardableResult
    public func cancel(_ id: UUID) async throws -> TransferItem {
        try await cancelReporting(id).item
    }

    /// `cancel`, saying what the regia answered (the app tells the
    /// videomaker, and keeps an upload the regia could not be told about to
    /// cancel it there later).
    public func cancelReporting(_ id: UUID) async throws -> CancelOutcome {
        await enterLaneToCancel(id)
        defer { leaveLane(id) }
        guard let item = try await store.item(id) else { throw TransferStoreError.notFound(id) }
        guard !item.state.isFinal else {
            return CancelOutcome(item: item, regia: item.state == .delivered ? .alreadyDelivered : .nothingOpen)
        }
        var regia = RegiaCancel.nothingOpen
        if let uploadID = item.uploadID {
            await transport.cancel(uploadID: uploadID)
            do {
                _ = try await server.cancelUpload(uploadID: uploadID)
                regia = .cancelled
            } catch {
                if case .api(let api) = error, api.code == .uploadClosed {
                    if let status = try? await server.uploadStatus(uploadID: uploadID, timeout: nil), status.status == .delivered {
                        let delivered = try await finishDelivered(id, uploadID: uploadID, partCount: status.partCount)
                        return CancelOutcome(item: delivered, regia: .alreadyDelivered)
                    }
                    // Closed and not delivered: failed or cancelled there already.
                    regia = .cancelled
                } else if Self.isRevocation(error) {
                    revocationSeen(answer: UploadRules.answer(for: error))
                    // The regia dropped this phone: nothing to tell it any more.
                    regia = .cancelled
                } else {
                    // No network, the regia busy, or the upload not visible
                    // (its evening is closed, 404): cancelled on the phone
                    // anyway; the caller tells the regia later.
                    regia = .notReached(uploadID: uploadID)
                }
            }
            tokens.remove(for: uploadID)
        }
        return CancelOutcome(item: try await dropFromPhone(id), regia: regia)
    }

    /// The same without the regia: its open upload is left for the caller to
    /// cancel later. Nothing here waits for the network, and it needs no
    /// `attach` (the queue may not have started yet).
    public func cancelOnPhone(_ id: UUID) async throws -> CancelOutcome {
        await enterLaneToCancel(id)
        defer { leaveLane(id) }
        guard let item = try await store.item(id) else { throw TransferStoreError.notFound(id) }
        guard !item.state.isFinal else {
            return CancelOutcome(item: item, regia: item.state == .delivered ? .alreadyDelivered : .nothingOpen)
        }
        if let uploadID = item.uploadID {
            await transport.cancel(uploadID: uploadID)
            tokens.remove(for: uploadID)
        }
        return CancelOutcome(
            item: try await dropFromPhone(id), regia: item.uploadID.map { .notReached(uploadID: $0) } ?? .nothingOpen)
    }

    /// The lane, for a cancel: while it waits, the preparation holding the
    /// lane sees it and stops.
    private func enterLaneToCancel(_ id: UUID) async {
        cancelsWaiting[id, default: 0] += 1
        await enterLane(id)
        if let waiting = cancelsWaiting[id], waiting > 1 {
            cancelsWaiting[id] = waiting - 1
        } else {
            cancelsWaiting[id] = nil
        }
    }

    /// Cancelled on the phone, its parts deleted (lane held).
    private func dropFromPhone(_ id: UUID) async throws -> TransferItem {
        forgetRuntime(of: id)
        staging.removeAll(for: id)
        // The upload id is dropped: an ended item never names a live upload.
        var patch = TransferPatch()
        patch.uploadID = .some(nil)
        patch.eventID = .some(nil)
        return try await store.update(id, event: .cancel, patch)
    }

    /// «Riprova» on a stopped item: resume with the parts on the phone, or
    /// back to «da preparare» when they are gone.
    @discardableResult
    public func retry(_ id: UUID) async throws -> TransferItem {
        await enterLane(id)
        defer { leaveLane(id) }
        guard let item = try await store.item(id) else { throw TransferStoreError.notFound(id) }
        guard item.state == .stopped else { return item }
        // «Riprova» now: a timed retry still pending has nothing left to do.
        diskFullWaits[id] = nil
        return try await retryStopped(item)
    }

    /// A stopped item back «in coda» with the parts on the phone, or back to
    /// «da preparare» when they are gone (lane held).
    private func retryStopped(_ item: TransferItem) async throws -> TransferItem {
        let id = item.id
        let partsReady =
            item.plan != nil && Set(item.missingParts).isSubset(of: staging.existingParts(for: id))
        if item.stopReason == .phoneSpaceLow {
            // The full parts written before the disk filled up stay.
            return try await reprepare(id, keepingParts: true)
        }
        if item.stopReason?.needsNewParts == true || !partsReady {
            return try await reprepare(id)
        }
        return try await store.update(id, event: .retry)
    }

    /// «Rimanda nella serata nuova»: the videomaker's choice for a stopped
    /// item (typically «serata cambiata»). The half upload stays in its
    /// evening on the regia, untouched (it belongs to that evening); the item
    /// forgets it and opens a new upload in the evening open now. The parts
    /// on the phone are reused when they are all there; otherwise (the old
    /// evening confirmed some and they were deleted) the item goes back to
    /// «da preparare» and the video is copied again.
    @discardableResult
    public func resendInCurrentEvening(_ id: UUID) async throws -> TransferItem {
        await enterLane(id)
        defer { leaveLane(id) }
        guard let item = try await store.item(id) else { throw TransferStoreError.notFound(id) }
        guard item.state == .stopped else {
            throw TransferStoreError.illegal(IllegalTransition(from: item.state, event: .retry))
        }
        if let uploadID = item.uploadID {
            await transport.cancel(uploadID: uploadID)
            tokens.remove(for: uploadID)
        }
        forgetRuntime(of: id)
        var patch = TransferPatch()
        patch.uploadID = .some(nil)
        patch.eventID = .some(nil)
        patch.confirmedParts = []
        let allParts =
            item.plan.map { Set(0..<$0.partCount).isSubset(of: staging.existingParts(for: id)) } ?? false
        if !allParts || item.stopReason?.needsNewParts == true {
            staging.removeAll(for: id)
            return try await store.update(id, event: .reprepare, patch)
        }
        eventID = nil
        let queued = try await store.update(id, event: .retry, patch)
        return try await openUpload(queued)
    }

    /// Retries every item stopped by a wait (no evening, not assigned, regia
    /// unreachable or busy) and sends it again.
    /// One item's error never holds the others back: it is skipped (its
    /// state already says what happened) and the pass goes on.
    public func retryWaiting() async throws {
        guard !isShutDown else { return }
        eventID = nil
        for item in try await store.items(in: [.stopped]) where item.stopReason?.clearsByItself == true {
            // iOS ended the wake: the rest waits for the next one.
            if Task.isCancelled { return }
            if item.stopReason == .regiaDiskFull, let wait = diskFullWaits[item.id], scheduler.uptime < wait.due {
                // Its timed retry comes later: a full disk is not asked again sooner.
                continue
            }
            do {
                let next = try await retry(item.id)
                if next.state == .queued {
                    try await send(item.id)
                }
            } catch {
                continue
            }
        }
    }

    /// After a launch (safe to call again later, e.g. back in the foreground):
    /// preparations cut by a quit start again (never one still running in
    /// this process); uploads in flight get a status check (scheduled: the
    /// regia says which parts it has and only the others are resent); part
    /// folders and upload tokens left by items that no longer hold them are
    /// deleted.
    public func resumeAfterLaunch() async throws {
        guard !isShutDown else { return }
        for listed in try await store.items(in: [.preparing]) where !preparingNow.contains(listed.id) {
            await enterLane(listed.id)
            if let item = try? await store.item(listed.id), item.state == .preparing, !preparingNow.contains(item.id) {
                // The full parts already written stay: the next preparation
                // checks them instead of writing them again (T16.13).
                _ = try? await reprepare(item.id, keepingParts: true)
            }
            leaveLane(listed.id)
        }
        for item in try await store.items(in: [.sending]) {
            requestPoll(item.id)
        }
        // Tokens listed BEFORE reading the items: a token is saved only after
        // its item holds the upload, so one listed here is held, or orphaned.
        let stored = tokens.storedUploadIDs()
        let live = try await store.items().filter { !$0.state.isFinal }
        let held = Set(live.compactMap(\.uploadID))
        for uploadID in stored where !held.contains(uploadID) {
            tokens.remove(for: uploadID)
        }
        for leftover in staging.itemIDsOnDisk().subtracting(live.map(\.id)) where !preparingNow.contains(leftover) {
            staging.removeAll(for: leftover)
        }
    }

    /// Asks the regia again about an item «in invio» (e.g. when the app comes
    /// back to the foreground). Schedules the check and returns.
    public func refresh(_ id: UUID) async {
        guard !isShutDown else { return }
        requestPoll(id)
    }

    /// Returns once no pass of `runOnce` runs (at once if none does). The
    /// app's background time (T16.13) is given back only after the pass the
    /// user left in the middle of has handed its parts to the session.
    /// A wake with time from iOS (T16.13): every item «in invio» with
    /// nothing of its upload travelling (iOS ended or dropped its tasks
    /// while the app slept) is asked about now: the regia's status
    /// confirms what it has, the missing parts go to the transport again,
    /// and a verifying upload is asked again every `statusPollInterval`
    /// until it is delivered. Returns when every such item is final,
    /// stopped, has parts travelling again, or `limit` (on the scheduler's
    /// clock) would be passed.
    public func catchUpSending(within limit: Duration) async {
        guard !isShutDown, let listed = try? await store.items(in: [.sending]) else { return }
        let deadline = scheduler.uptime + limit
        for item in listed {
            await catchUp(item.id, deadline: deadline)
        }
    }

    private func catchUp(_ id: UUID, deadline: Duration) async {
        // When this item may be asked again (on the scheduler's clock).
        var nextAsk = scheduler.uptime
        // A wake iOS ends early cancels it: what is left waits for the next.
        while !isShutDown && !Task.isCancelled {
            guard let item = try? await store.item(id), item.state == .sending, let uploadID = item.uploadID else {
                return
            }
            // Parts on their way: the background session brings them in.
            guard !arriving.keys.contains(where: { $0.itemID == id }),
                (await transport.inFlight(uploadID: uploadID)).isEmpty
            else { return }
            // A resend waiting out its delay, a status check already
            // scheduled, or a step in the item's lane (running or queued: a
            // status check clears its mark as it enters the lane) does the
            // asking: wait for it, never ask next to it.
            let scheduled =
                pollScheduled.contains(id) || lanes[id] != nil
                || resendPending.contains(where: { $0.itemID == id && $0.uploadID == uploadID })
            let wait = scheduled ? configuration.statusPollInterval : nextAsk - scheduler.uptime
            if wait > .zero {
                guard scheduler.uptime + wait <= deadline else { return }
                await pause(wait)
                continue
            }
            // The request itself ends by the deadline too, and needs time
            // for its answer: with less than `catchUpAskFloor` left it is
            // not sent (the next wake or the foreground asks).
            let left = deadline - scheduler.uptime
            guard left >= Self.catchUpAskFloor else { return }
            nextAsk = scheduler.uptime + configuration.statusPollInterval
            if (pollBudget[id] ?? 0) < 1 { pollBudget[id] = 1 }
            await pollStep(id, timeout: min(left, Self.statusRequestTimeout), cutShort: left < Self.statusRequestTimeout)
        }
    }

    /// The longest a status request waits for its answer (the client's own).
    static let statusRequestTimeout: Duration = .seconds(15)
    /// The least time left for a status request of a wake's catch-up.
    static let catchUpAskFloor: Duration = .seconds(3)

    /// The foreground's safety net (called on the app's timer while it is
    /// active): every item «in invio» with nothing of its upload travelling,
    /// arriving or scheduled (a step lost to a path no rule foresaw) gets a
    /// status check, scheduled, with the usual budget. Returns at once.
    public func followIdleSending() async {
        guard !isShutDown, let listed = try? await store.items(in: [.sending]) else { return }
        for item in listed {
            guard let uploadID = item.uploadID else { continue }
            let ours = { (key: PartKey) in key.itemID == item.id && key.uploadID == uploadID }
            guard !arriving.keys.contains(where: ours), !resendPending.contains(where: ours),
                !pollScheduled.contains(item.id), !openScheduled.contains(item.id), !lostPending.contains(uploadID),
                lanes[item.id] == nil
            else { continue }
            guard (await transport.inFlight(uploadID: uploadID)).isEmpty else { continue }
            requestPoll(item.id)
        }
    }

    /// Waits `delay` on the scheduler's clock (no lane held).
    private func pause(_ delay: Duration) async {
        await withCheckedContinuation { (resume: CheckedContinuation<Void, Never>) in
            scheduler.schedule(after: delay) { resume.resume() }
        }
    }

    public func waitForPass() async {
        guard passRunning else { return }
        await withCheckedContinuation { passWaiters.append($0) }
    }

    /// One pass of the queue for the app: prepares the oldest «da preparare»
    /// items while few items hold parts, and sends the «in coda» ones. An
    /// item that fails is skipped; the others still go. One pass at a time:
    /// a call while a pass runs returns at once.
    /// `source` gives the bytes of an item (nil: not readable now).
    public func runOnce(source: @Sendable (TransferItem) -> (any ChunkSource)?) async throws {
        guard !passRunning, !isShutDown else { return }
        passRunning = true
        defer {
            passRunning = false
            let waiting = passWaiters
            passWaiters = []
            waiting.forEach { $0.resume() }
        }
        for item in try await store.items(in: [.toPrepare]) {
            // iOS ended the wake: the rest waits for the next one.
            if Task.isCancelled { return }
            // Counted again before each one: items prepared elsewhere count
            // too, and so do those stopped «spazio insufficiente» that kept
            // their parts («Riprova» resumes them). Other stopped items do
            // not: one left waiting must never hold the whole queue.
            let travelling = try await store.items(in: [.preparing, .queued, .sending]).count
            let keeping = try await store.items(in: [.stopped]).filter {
                $0.stopReason == .phoneSpaceLow && staging.bytesUsed(for: $0.id) > 0
            }.count
            let withParts = travelling + keeping
            guard withParts < configuration.maxItemsWithParts else { break }
            guard let chunks = source(item) else {
                // Decided in the lane, on the item as it is now: the list
                // read above may be stale.
                await enterLane(item.id)
                if let current = try? await store.item(item.id), current.state == .toPrepare {
                    _ = try? await stop(item.id, .originalUnavailable)
                }
                leaveLane(item.id)
                continue
            }
            // One item's error never holds the others back.
            _ = try? await prepare(item.id, from: chunks)
        }
        for item in try await store.items(in: [.queued]) {
            if Task.isCancelled { return }
            _ = try? await send(item.id)
        }
    }

    // MARK: - Opening (lane held)

    /// Opens (or resumes) the upload of a queued item, then starts its
    /// missing parts or schedules a status check. Every opening bumps the
    /// epoch; nothing of an earlier opening is left travelling.
    private func openUpload(_ item: TransferItem) async throws -> TransferItem {
        let id = item.id
        guard item.state == .queued, let size = item.size, let sha256 = item.sha256, let plan = item.plan else {
            throw TransferStoreError.illegal(IllegalTransition(from: item.state, event: .uploadOpened))
        }
        guard Set(item.missingParts).isSubset(of: staging.existingParts(for: id)) else {
            return try await reprepare(id)
        }
        notBefore[id] = nil
        let previous = item.uploadID
        if let previous {
            await transport.cancel(uploadID: previous)
        }
        if item.eventID != nil {
            // A resume: ask `/me` which evening is open now.
            eventID = nil
        }
        var opened: UploadOpenResult?
        var openedIn: String?
        for _ in 0..<2 {
            let event: String
            switch await currentEvent() {
            case .success(let value): event = value
            case .failure(let error):
                if let unchanged = try await leftAsItIs(id) { return unchanged }
                return try await stopForError(id, error)
            }
            if isShutDown, let current = try await store.item(id) { return current }
            if let bound = item.eventID, bound != event {
                // Opened in another evening: it waits there, parts kept,
                // nothing opened in this one.
                return try await stop(id, .eventChanged)
            }
            let request = UploadCreate(
                eventID: event, recordingID: item.recordingID, originalName: item.originalName, size: size,
                sha256: sha256, partSize: plan.partSize, partCount: plan.partCount)
            do {
                opened = try await server.openUpload(request)
                openedIn = event
                break
            } catch {
                // Cancelled while `POST /uploads` travelled: the regia may
                // have opened the upload; the next opening resumes it (the
                // request is idempotent per recording, PROTOCOL.md § 10), or
                // the regia lets it expire.
                if let unchanged = try await leftAsItIs(id) { return unchanged }
                if case .api(let api) = error, api.code == .eventChanged || api.code == .noEventOpen {
                    eventID = nil
                    if api.code == .eventChanged { continue }
                }
                return try await stopForError(id, error)
            }
        }
        if isShutDown, let current = try await store.item(id) {
            // Shut down while the regia answered: this runtime writes nothing
            // more (the new pairing's queue owns the item now).
            return current
        }
        guard let opened, let openedIn else {
            // The evening changed twice in a row: wait like for no evening.
            return try await stop(id, .noEventOpen)
        }
        let upload = opened.upload
        if let previous, previous != upload.uploadID {
            // Another upload now: the old one's token and counts mean nothing.
            tokens.remove(for: previous)
            forgetFailures(of: id)
        }

        if upload.status == .delivered {
            // «già ricevuto»: the regia has this recording already.
            var patch = TransferPatch()
            patch.uploadID = upload.uploadID
            patch.alreadyReceived = true
            patch.confirmedParts = Array(0..<plan.partCount)
            let delivered = try await store.update(id, event: .delivered, patch)
            staging.removeAll(for: id)
            tokens.remove(for: upload.uploadID)
            forgetRuntime(of: id)
            return delivered
        }
        if upload.partSize != plan.partSize || upload.partCount != plan.partCount {
            // A resumed upload keeps its original part size: split again.
            var patch = TransferPatch()
            patch.partSize = upload.partSize
            patch.uploadID = upload.uploadID
            patch.eventID = openedIn
            staging.removeAll(for: id)
            forgetFailures(of: id)
            return try await store.update(id, event: .reprepare, patch)
        }
        var patch = TransferPatch()
        patch.uploadID = upload.uploadID
        patch.eventID = openedIn
        patch.confirmedParts = upload.receivedParts
        let cancelling = cancelsWaiting[id] != nil
        let missing = Set(0..<plan.partCount).subtracting(upload.receivedParts)
        if upload.uploadToken == nil && upload.status == .receiving && !missing.isEmpty && !cancelling {
            // An open upload without its token (a regia fault): nothing can
            // travel. Wait, never loop.
            return try await stop(id, .regiaNotReady, patch: patch)
        }
        patch.uploadEpoch = item.uploadEpoch + 1
        let sending = try await store.update(id, event: .uploadOpened, patch)
        for index in upload.receivedParts {
            staging.removePart(for: id, index: index)
        }
        if cancelling {
            // The cancel waiting for this lane runs next and cancels this
            // upload on the regia: no token kept, nothing started.
            return sending
        }
        // The token is saved only once the item holds the upload; no part
        // travels without it.
        if let token = upload.uploadToken {
            do {
                try tokens.save(token, for: upload.uploadID)
            } catch {
                return try await stop(id, .keychainUnavailable, ifUploadID: upload.uploadID)
            }
        }
        guard upload.status == .receiving, !sending.missingParts.isEmpty, let token = upload.uploadToken else {
            requestPoll(id)
            return sending
        }
        await startParts(sending, token: token)
        return try await store.item(id) ?? sending
    }

    /// Schedules the opening of an item put back «in coda» by the queue;
    /// until then `send` (and so `runOnce`, `retryWaiting`) leaves it alone.
    private func scheduleOpen(_ id: UUID, after delay: Duration) {
        notBefore[id] = scheduler.uptime + delay
        guard openScheduled.insert(id).inserted else { return }
        scheduler.schedule(after: delay) { [self] in await openStep(id) }
    }

    private func openStep(_ id: UUID) async {
        guard !isShutDown else { return }
        await enterLane(id)
        defer { leaveLane(id) }
        openScheduled.remove(id)
        guard let item = try? await store.item(id), item.state == .queued else { return }
        _ = try? await openUpload(item)
    }

    /// The wait before an automatic reopening (`retryDelay` times the
    /// reopenings in the window, this one included), or `nil` past
    /// `maxReopensPerWindow` per `reopenWindow`. Counts this one.
    private func reopenDelay(_ id: UUID) -> Duration? {
        let now = scheduler.uptime
        var recent = (reopenTimes[id] ?? []).filter { now - $0 < configuration.reopenWindow }
        guard recent.count < configuration.maxReopensPerWindow else {
            reopenTimes[id] = recent
            return nil
        }
        recent.append(now)
        reopenTimes[id] = recent
        return configuration.retryDelay * recent.count
    }

    /// The upload token is not (or no longer) known: reopening the upload
    /// (idempotent per recording) gives a new one; past the limit, the item
    /// waits.
    private func reopen(_ item: TransferItem, uploadID: String) async {
        await transport.cancel(uploadID: uploadID)
        guard let delay = reopenDelay(item.id) else {
            _ = try? await stop(item.id, .regiaNotReady, ifUploadID: uploadID)
            return
        }
        guard (try? await store.update(item.id, event: .retry, ifUploadID: uploadID)) != nil else { return }
        scheduleOpen(item.id, after: delay)
    }

    /// `upload_not_found`: the evening open now does not know the upload.
    /// Opened in another evening, it is not lost: it waits there with its
    /// parts and confirmations («serata cambiata»). In the evening it was
    /// opened in, the regia lost it: back to «in coda» for a new upload,
    /// opened by a scheduled step, within the reopening limit.
    private func uploadLost(_ item: TransferItem, uploadID: String) async {
        await transport.cancel(uploadID: uploadID)
        eventID = nil
        switch await currentEvent() {
        case .failure(let error):
            // Cancelled while `GET /me` travelled (iOS ended the wake): its
            // failure says nothing about the regia. The item stays as it is
            // («in invio»): the next wake asks its status again.
            if Task.isCancelled { return }
            _ = try? await stopForError(item.id, error, ifUploadID: uploadID)
        case .success(let open) where item.eventID != nil && item.eventID != open:
            _ = try? await stop(item.id, .eventChanged, ifUploadID: uploadID)
        case .success:
            tokens.remove(for: uploadID)
            var patch = TransferPatch()
            patch.uploadID = .some(nil)
            patch.confirmedParts = []
            guard let delay = reopenDelay(item.id) else {
                _ = try? await stop(item.id, .regiaNotReady, patch: patch, ifUploadID: uploadID)
                return
            }
            guard (try? await store.update(item.id, event: .retry, patch, ifUploadID: uploadID)) != nil else {
                return
            }
            forgetFailures(of: item.id)
            scheduleOpen(item.id, after: delay)
        }
    }

    /// `uploadLost` for a part's `upload_not_found`, in the item's lane,
    /// if the item still holds that opening of the upload.
    private func uploadLostStep(_ id: UUID, uploadID: String, epoch: Int) async {
        guard !isShutDown else { return }
        await enterLane(id)
        defer { leaveLane(id) }
        lostPending.remove(uploadID)
        if let item = try? await store.item(id), item.state == .sending, item.uploadID == uploadID,
            item.uploadEpoch == epoch
        {
            await uploadLost(item, uploadID: uploadID)
        }
        // Still on that upload (another opening took over, say): the parts
        // given up meanwhile decide, as after any event.
        await stopWhenOnlyGivenUpLeft(id, uploadID: uploadID, handling: nil)
    }

    // MARK: - Transport events

    public func handle(_ event: PartEvent) async {
        guard !isShutDown else { return }
        let id = event.itemID
        let key = PartKey(itemID: id, uploadID: event.uploadID, index: event.index)
        // Counted before waiting for the lane: a step holding it (the ask
        // after a network error) must not send this part again.
        arriving[key, default: 0] += 1
        defer {
            if let left = arriving[key], left > 1 { arriving[key] = left - 1 } else { arriving[key] = nil }
        }
        await enterLane(id)
        defer { leaveLane(id) }
        await handleInLane(event, key: key)
        // Every way out, early ones included: a part given up earlier may
        // now be all that is left of the upload.
        await stopWhenOnlyGivenUpLeft(id, uploadID: event.uploadID, handling: key)
    }

    private func handleInLane(_ event: PartEvent, key: PartKey) async {
        let id = event.itemID
        guard let item = try? await store.item(id), item.state == .sending, item.uploadID == event.uploadID,
            item.uploadEpoch == event.epoch
        else {
            // A late event of an upload that ended, or of an earlier opening.
            return
        }
        if case .failure = event.result, item.confirmedParts.contains(event.index) {
            // A second copy of a part the regia already has (its file is
            // gone from the phone): nothing to do, above all no new parts.
            return
        }
        switch event.result {
        case .success(let received):
            failures[key] = nil
            givenUp[key] = nil
            closedSeen.remove(id)
            closedRechecks[id] = nil
            diskFullStops[id] = nil
            var patch = TransferPatch()
            patch.confirm = [event.index]
            guard let updated = try? await store.update(id, patch, ifUploadID: event.uploadID) else { return }
            staging.removePart(for: id, index: event.index)
            if received.status != .receiving || updated.missingParts.isEmpty {
                requestPoll(id)
            }
        case .failure(let failure):
            await partFailed(failure, item: item, key: key)
        }
    }

    /// Parts given up (`givenUp`) and nothing else of the upload travelling,
    /// arriving or scheduled: the item waits with their reason, its parts
    /// kept; `retryWaiting` resumes it. `handling`: the event being handled
    /// now (it still counts as arriving). Lane held.
    private func stopWhenOnlyGivenUpLeft(_ id: UUID, uploadID: String, handling: PartKey?) async {
        let ours = { (key: PartKey) in key.itemID == id && key.uploadID == uploadID }
        guard givenUp.keys.contains(where: ours) else { return }
        // Its `upload_not_found` step decides first (a new upload, a wait
        // for the evening): the given-up reason is no longer the item's.
        guard !lostPending.contains(uploadID) else { return }
        guard !arriving.keys.contains(where: { ours($0) && $0 != handling }) else { return }
        guard !resendPending.contains(where: ours) else { return }
        guard let item = try? await store.item(id), item.state == .sending, item.uploadID == uploadID else {
            givenUp = givenUp.filter { !ours($0.key) }
            return
        }
        // A given-up part the regia confirmed since (a status, an ask) is
        // given up no more.
        givenUp = givenUp.filter { !ours($0.key) || !item.confirmedParts.contains($0.key.index) }
        // Given up, then sent again by a sibling's ask: it travels again.
        guard (await transport.inFlight(uploadID: uploadID)).isEmpty else { return }
        guard !item.missingParts.isEmpty else {
            givenUp = givenUp.filter { !ours($0.key) }
            requestPoll(id)
            return
        }
        guard let reason = givenUp.first(where: { ours($0.key) })?.value else {
            // Every given-up part came in, others are missing and nothing
            // sends them: send them now.
            if let token = tokens.token(for: uploadID) {
                await startParts(item, token: token)
            } else {
                await reopen(item, uploadID: uploadID)
            }
            return
        }
        _ = try? await stop(id, reason, ifUploadID: uploadID)
    }

    private func partFailed(_ failure: PartFailure, item: TransferItem, key: PartKey) async {
        switch failure {
        case .api(let api):
            switch api.code {
            case .uploadClosed:
                // The status check says what the regia has; if it asks for
                // parts again, that counts (`maxClosedRechecks`).
                closedSeen.insert(item.id)
                requestPoll(item.id)
            case .tokenInvalid, .sessionExpired:
                await reopen(item, uploadID: key.uploadID)
            case .uploadNotFound:
                // Its GET /me is a scheduled step, never awaited here: the
                // transport's events (one consumer for the whole session)
                // must not wait for the network.
                await transport.cancel(uploadID: key.uploadID)
                let epoch = item.uploadEpoch
                lostPending.insert(key.uploadID)
                scheduler.schedule(after: .zero) { [self] in
                    await uploadLostStep(item.id, uploadID: key.uploadID, epoch: epoch)
                }
            case .deviceRevoked, .deviceUnknown:
                _ = try? await revoked(item.id, answer: RegiaAnswer(api))
            case .partOutOfRange:
                // The regia's part count is not ours: write the parts again.
                await transport.cancel(uploadID: key.uploadID)
                _ = try? await stop(
                    item.id, .uploadFailed, answer: RegiaAnswer(api), cleanup: true, ifUploadID: key.uploadID)
            case .checksumMismatch, .partSizeMismatch:
                await retryPart(item, key: key, exhausted: .uploadFailed)
            case .requestTimeout, .serverBusy:
                // Transient (PROTOCOL.md § 1-2): that part again, later and
                // later; spent, the item waits with a reason that clears by
                // itself, never a hard stop.
                await retryPart(
                    item, key: key, exhausted: api.code == .serverBusy ? .regiaNotReady : .regiaUnreachable)
            case .diskFull:
                // The regia's disk is full: resending at once only fills it
                // again. Stopped with its reason, the parts stay on the phone;
                // the queue resumes the same upload by itself after a gentle
                // wait (`diskFullRetryDelays`), «Riprova» sooner.
                await transport.cancel(uploadID: key.uploadID)
                _ = try? await stopForError(item.id, .api(api), ifUploadID: key.uploadID)
            default:
                if api.statusClass == .serverError {
                    await retryPart(item, key: key, exhausted: .regiaNotReady)
                } else {
                    await transport.cancel(uploadID: key.uploadID)
                    _ = try? await stopForError(item.id, .api(api), ifUploadID: key.uploadID)
                }
            }
        case .transport, .invalidResponse:
            // The answer may have been lost on the way (PROTOCOL.md § 1):
            // the part may be in already, or refused for a reason that
            // holds for every part. Ask the regia before sending it again.
            await retryPart(item, key: key, exhausted: .regiaUnreachable, askFirst: true)
        case .serverIdentityMismatch:
            await transport.cancel(uploadID: key.uploadID)
            _ = try? await stop(item.id, .serverIdentityChanged, ifUploadID: key.uploadID)
        case .fileUnreadable:
            await transport.cancel(uploadID: key.uploadID)
            _ = try? await reprepare(item.id)
        }
    }

    /// Schedules one failed part again (only that one), after
    /// `retryDelay * failures`; stops the item at `maxPartAttempts` failures.
    /// `askFirst`: after a network error, the resend first asks the regia
    /// what it has (`resendStep`).
    private func retryPart(_ item: TransferItem, key: PartKey, exhausted: StopReason, askFirst: Bool = false) async {
        let count = (failures[key] ?? 0) + 1
        guard count < configuration.maxPartAttempts else {
            guard exhausted.clearsByItself, !exhausted.needsNewParts else {
                // The part itself is wrong (checksum): new parts for all.
                await transport.cancel(uploadID: key.uploadID)
                _ = try? await stop(item.id, exhausted, cleanup: exhausted.needsNewParts, ifUploadID: key.uploadID)
                return
            }
            // Only this part's own retries end: the parts still travelling
            // go on, and the item waits (a reason that clears by itself)
            // once nothing of the upload travels.
            givenUp[key] = exhausted
            await stopWhenOnlyGivenUpLeft(item.id, uploadID: key.uploadID, handling: nil)
            return
        }
        failures[key] = count
        let epoch = item.uploadEpoch
        let scheduledAt = scheduler.uptime
        if askFirst {
            backingOff[key] = nil
        } else {
            backingOff[key] = epoch
        }
        resendPending.insert(key)
        scheduler.schedule(after: configuration.retryDelay * count) { [self] in
            await resendStep(key, epoch: epoch, askFirst: askFirst, scheduledAt: scheduledAt)
        }
    }

    private func resendStep(_ key: PartKey, epoch: Int, askFirst: Bool, scheduledAt: Duration) async {
        guard !isShutDown else { return }
        let id = key.itemID
        await enterLane(id)
        defer { leaveLane(id) }
        if !askFirst, backingOff[key] == epoch { backingOff[key] = nil }
        resendPending.remove(key)
        guard let item = await resendable(key, epoch: epoch) else {
            await stopWhenOnlyGivenUpLeft(id, uploadID: key.uploadID, handling: nil)
            return
        }
        if askFirst {
            if let failed = askFailedAt[key.uploadID]?.at, failed > scheduledAt {
                // A sibling part asked in this round and got no answer.
                await retryPart(item, key: key, exhausted: .regiaUnreachable, askFirst: true)
                return
            }
            // The answers settle every missing part of the upload at once:
            // the other parts' steps find theirs started and stop.
            await askBeforeResending(item, key: key)
            // Whatever the answers were («the part was in» included): a
            // part given up earlier may be all that is left.
            await stopWhenOnlyGivenUpLeft(id, uploadID: key.uploadID, handling: nil)
            return
        }
        guard let part = partUpload(item, index: key.index) else {
            // A part file is gone (storage cleaned up): write them again.
            await transport.cancel(uploadID: key.uploadID)
            _ = try? await reprepare(id)
            return
        }
        guard let token = tokens.token(for: key.uploadID) else {
            await reopen(item, uploadID: key.uploadID)
            return
        }
        await transport.start([part], token: token)
    }

    /// The item, if the part is still one to send: same upload and opening,
    /// not confirmed, not already with the transport.
    private func resendable(_ key: PartKey, epoch: Int) async -> TransferItem? {
        guard let item = try? await store.item(key.itemID), item.state == .sending, item.uploadID == key.uploadID,
            item.uploadEpoch == epoch, !item.confirmedParts.contains(key.index)
        else { return nil }
        guard arriving[key] == nil else { return nil }
        guard !(await transport.inFlight(uploadID: key.uploadID)).contains(key.index) else { return nil }
        return item
    }

    /// After a network error on a part (PROTOCOL.md § 1): `GET /uploads/{id}`
    /// first, then `GET /me` if the upload is still receiving, then every
    /// part the regia lacks again (not only this one: one ask per upload).
    /// The answers may settle it otherwise: the part was in, the upload
    /// ended or was lost, the phone was taken out of the evening, or the
    /// regia is still out of reach (another try is scheduled, within the
    /// same attempt count). Lane held.
    private func askBeforeResending(_ item: TransferItem, key: PartKey) async {
        let id = item.id
        let uploadID = key.uploadID
        let status: UploadStatusOut
        do {
            status = try await server.uploadStatus(uploadID: uploadID, timeout: nil)
        } catch {
            guard !isShutDown else { return }
            if Self.isTransient(error) {
                askFailedAt[uploadID] = (id, scheduler.uptime)
                await retryPart(item, key: key, exhausted: .regiaUnreachable, askFirst: true)
            } else {
                await statusFailed(item, uploadID: uploadID, error: error)
            }
            return
        }
        askFailedAt[uploadID] = nil
        guard !isShutDown, status.status == .receiving else {
            // Verifying (every part is in) or final: the status check reads
            // it again and acts on it, as after the last part.
            if !isShutDown { requestPoll(id) }
            return
        }
        var patch = TransferPatch()
        patch.confirm = status.receivedParts
        guard let updated = try? await store.update(id, patch, ifUploadID: uploadID) else { return }
        for index in status.receivedParts {
            staging.removePart(for: id, index: index)
        }
        if updated.confirmedParts.contains(key.index) {
            // The part was in: only its answer was lost.
            failures[key] = nil
            return
        }
        do {
            let me = try await server.me()
            guard !isShutDown else { return }
            guard me.event != nil, me.assigned else {
                // Taken out of the evening (or no evening open): every part
                // would be refused. The item waits; the queue resumes it.
                let code: APIErrorCode = me.event == nil ? .noEventOpen : .notAssigned
                let reason: StopReason = code == .noEventOpen ? .noEventOpen : .notAssigned
                eventID = nil
                await transport.cancel(uploadID: uploadID)
                _ = try? await stopForError(
                    id, .api(APIError(httpStatus: code.documentedHTTPStatus ?? 403, code: code, message: reason.label)),
                    ifUploadID: uploadID)
                return
            }
        } catch {
            guard !isShutDown else { return }
            if Self.isTransient(error) {
                askFailedAt[uploadID] = (id, scheduler.uptime)
                await retryPart(updated, key: key, exhausted: .regiaUnreachable, askFirst: true)
            } else {
                await transport.cancel(uploadID: uploadID)
                _ = try? await stopForError(id, error, ifUploadID: uploadID)
            }
            return
        }
        // The answers took time: read the item again (an event or a status
        // check may have confirmed or started parts, or the upload reopened).
        guard let current = try? await store.item(id), current.state == .sending, current.uploadID == uploadID,
            current.uploadEpoch == item.uploadEpoch
        else { return }
        guard let token = tokens.token(for: uploadID) else {
            await reopen(current, uploadID: uploadID)
            return
        }
        await startParts(current, token: token)
    }

    /// A failure that says nothing about the upload: the regia was out of
    /// reach or busy. Worth another try later.
    static func isTransient(_ error: MobileAPIError) -> Bool {
        switch error {
        case .transport, .invalidResponse: return true
        case .api(let api):
            return api.code == .requestTimeout || api.code == .serverBusy || api.statusClass == .serverError
        default: return false
        }
    }

    // MARK: - Status

    /// Schedules a status check with a new budget of `maxStatusPolls`,
    /// unless one is already pending (then only the budget is renewed).
    private func requestPoll(_ id: UUID) {
        pollBudget[id] = configuration.maxStatusPolls
        schedulePoll(id, after: .zero)
    }

    private func schedulePoll(_ id: UUID, after delay: Duration) {
        guard pollScheduled.insert(id).inserted else { return }
        scheduler.schedule(after: delay) { [self] in await pollStep(id) }
    }

    /// One `GET /uploads/{id}` in the item's lane, and what its answer says:
    /// final (delivered, failed, cancelled), parts missing (started again),
    /// or still verifying (another check after `statusPollInterval`, within
    /// the budget).
    /// `cutShort`: `timeout` is the catch-up's own bound, shorter than the
    /// client's: a timeout then says only «no answer yet», never that the
    /// regia is unreachable (the item stays as it is for the next wake).
    private func pollStep(_ id: UUID, timeout: Duration? = nil, cutShort: Bool = false) async {
        guard !isShutDown else { return }
        await enterLane(id)
        defer { leaveLane(id) }
        pollScheduled.remove(id)
        let left = pollBudget[id] ?? 0
        guard left > 0 else {
            pollBudget[id] = nil
            return
        }
        pollBudget[id] = left - 1
        guard let item = try? await store.item(id), item.state == .sending, let uploadID = item.uploadID else {
            pollBudget[id] = nil
            return
        }
        let status: UploadStatusOut
        do {
            status = try await server.uploadStatus(uploadID: uploadID, timeout: timeout)
        } catch {
            pollBudget[id] = nil
            // A catch-up cut short (iOS ended the wake): the request was
            // cancelled, it says nothing about the upload. Nor does a
            // timeout of the catch-up's own, shorter bound.
            guard !Task.isCancelled else { return }
            if cutShort, error == .transport(.timedOut) { return }
            await statusFailed(item, uploadID: uploadID, error: error)
            return
        }
        guard !isShutDown else { return }
        let afterClosed = closedSeen.remove(id) != nil
        switch status.status {
        case .delivered:
            pollBudget[id] = nil
            _ = try? await finishDelivered(id, uploadID: uploadID, partCount: status.partCount)
        case .failed:
            pollBudget[id] = nil
            tokens.remove(for: uploadID)
            await transport.cancel(uploadID: uploadID)
            // The join ran out of disk on the regia: the file was fine, the
            // regia has no room («disco della regia pieno»). Any other
            // reason: the regia refused the file. Either way the upload is
            // over: the next try is a new upload with new parts.
            let reason: StopReason = status.reason == .diskFull ? .regiaDiskFull : .uploadFailed
            let answer =
                reason == .uploadFailed
                ? status.reason.map {
                    RegiaAnswer(code: $0, message: "La regia ha rifiutato il file (\($0.rawValue)): va rimandato.")
                } : nil
            _ = try? await stop(
                id, reason, answer: answer, cleanup: true, forgetUpload: true, ifUploadID: uploadID)
        case .cancelled:
            pollBudget[id] = nil
            tokens.remove(for: uploadID)
            await transport.cancel(uploadID: uploadID)
            _ = try? await stop(id, .cancelledByRegia, cleanup: true, forgetUpload: true, ifUploadID: uploadID)
        case .verifying, .receiving:
            var patch = TransferPatch()
            patch.confirm = status.receivedParts
            guard let updated = try? await store.update(id, patch, ifUploadID: uploadID) else {
                pollBudget[id] = nil
                return
            }
            for index in status.receivedParts {
                staging.removePart(for: id, index: index)
            }
            if status.status == .receiving && !updated.missingParts.isEmpty {
                pollBudget[id] = nil
                if afterClosed {
                    let rechecks = (closedRechecks[id] ?? 0) + 1
                    guard rechecks <= configuration.maxClosedRechecks else {
                        // A part says closed, the status says receiving, again
                        // and again: wait instead of going round.
                        await transport.cancel(uploadID: uploadID)
                        _ = try? await stop(id, .regiaNotReady, ifUploadID: uploadID)
                        return
                    }
                    closedRechecks[id] = rechecks
                }
                if let token = tokens.token(for: uploadID) {
                    await startParts(updated, token: token)
                } else {
                    await reopen(updated, uploadID: uploadID)
                }
                return
            }
            if left > 1 {
                schedulePoll(id, after: configuration.statusPollInterval)
            } else {
                pollBudget[id] = nil
            }
        }
    }

    private func statusFailed(_ item: TransferItem, uploadID: String, error: MobileAPIError) async {
        guard !isShutDown else { return }
        if case .api(let api) = error, api.code == .uploadNotFound {
            await uploadLost(item, uploadID: uploadID)
            return
        }
        await transport.cancel(uploadID: uploadID)
        _ = try? await stopForError(item.id, error, ifUploadID: uploadID)
    }

    // MARK: - Helpers (lane held)

    /// Starts every missing part that the transport does not already hold.
    private func startParts(_ item: TransferItem, token: Secret) async {
        guard let uploadID = item.uploadID else { return }
        let busy = await transport.inFlight(uploadID: uploadID)
        var parts: [PartUpload] = []
        for index in item.missingParts where !busy.contains(index) {
            let key = PartKey(itemID: item.id, uploadID: uploadID, index: index)
            // Its event waits for the lane, or its own delayed step sends it.
            if arriving[key] != nil || backingOff[key] == item.uploadEpoch { continue }
            guard let part = partUpload(item, index: index) else {
                // A part file is gone (storage cleaned up): write them again.
                await transport.cancel(uploadID: uploadID)
                _ = try? await reprepare(item.id)
                return
            }
            parts.append(part)
        }
        if !parts.isEmpty {
            await transport.start(parts, token: token)
        }
    }

    private func partUpload(_ item: TransferItem, index: Int) -> PartUpload? {
        guard let uploadID = item.uploadID, let plan = item.plan, let length = plan.length(ofPart: index),
            index < item.partHashes.count
        else { return nil }
        let url = staging.partURL(for: item.id, index: index)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return PartUpload(
            itemID: item.id, epoch: item.uploadEpoch, uploadID: uploadID, index: index, fileURL: url, length: length,
            sha256: item.partHashes[index])
    }

    private func finishDelivered(_ id: UUID, uploadID: String, partCount: Int) async throws -> TransferItem {
        var patch = TransferPatch()
        patch.confirmedParts = Array(0..<partCount)
        let item = try await store.update(id, event: .delivered, patch, ifUploadID: uploadID)
        tokens.remove(for: uploadID)
        staging.removeAll(for: id)
        forgetRuntime(of: id)
        return item
    }

    private func reprepare(_ id: UUID, keepingParts: Bool = false) async throws -> TransferItem {
        if !keepingParts { staging.removeAll(for: id) }
        forgetFailures(of: id)
        return try await store.update(id, event: .reprepare)
    }

    private func forgetFailures(of id: UUID) {
        failures = failures.filter { $0.key.itemID != id }
        backingOff = backingOff.filter { $0.key.itemID != id }
        resendPending = resendPending.filter { $0.itemID != id }
        givenUp = givenUp.filter { $0.key.itemID != id }
        askFailedAt = askFailedAt.filter { $0.value.itemID != id }
    }

    /// Drops the in-memory bookkeeping of an item that ended.
    private func forgetRuntime(of id: UUID) {
        forgetFailures(of: id)
        reopenTimes[id] = nil
        pollBudget[id] = nil
        notBefore[id] = nil
        closedSeen.remove(id)
        closedRechecks[id] = nil
        diskFullStops[id] = nil
        diskFullWaits[id] = nil
    }

    /// The timed retry of an item just stopped «disco della regia pieno».
    private func scheduleDiskFullRetry(_ id: UUID) {
        let count = (diskFullStops[id] ?? 0) + 1
        diskFullStops[id] = count
        let delays = configuration.diskFullRetryDelays
        let delay = delays.isEmpty ? Duration.seconds(120) : delays[min(count, delays.count) - 1]
        diskFullTickets += 1
        let ticket = diskFullTickets
        diskFullWaits[id] = (ticket, scheduler.uptime + delay)
        scheduler.schedule(after: delay) { [self] in await diskFullStep(id, ticket: ticket) }
    }

    /// The timed retry: the same upload resumed with the parts on the phone
    /// (a new `POST /uploads` that the regia answers with what it has), or,
    /// when the parts are gone (a join that failed), back to «da preparare»
    /// for the next pass, which copies the video again and opens a new upload.
    /// Still full: the item stops again and waits the next delay.
    private func diskFullStep(_ id: UUID, ticket: Int) async {
        guard !isShutDown else { return }
        await enterLane(id)
        defer { leaveLane(id) }
        guard diskFullWaits[id]?.ticket == ticket else { return }
        diskFullWaits[id] = nil
        guard let item = try? await store.item(id), item.state == .stopped, item.stopReason == .regiaDiskFull,
            let next = try? await retryStopped(item)
        else { return }
        if next.state == .queued {
            _ = try? await openUpload(next)
        }
    }

    /// Stops an item. `cleanup` deletes its parts; `forgetUpload` drops the
    /// upload the regia closed (failed, cancelled), so the next try opens a
    /// new one in the evening open then; `patch` carries more changes.
    /// With `ifUploadID`, only while the item still holds that upload.
    @discardableResult
    private func stop(
        _ id: UUID, _ reason: StopReason, answer: RegiaAnswer? = nil, cleanup: Bool = false,
        forgetUpload: Bool = false, patch base: TransferPatch = TransferPatch(), ifUploadID: String? = nil
    ) async throws -> TransferItem {
        // Shut down: an answer that arrives now (a call the closed session
        // refused) says nothing about the item.
        if isShutDown, let current = try await store.item(id) { return current }
        var patch = base
        patch.stopMessage = answer?.message
        patch.stopCode = answer?.code
        if cleanup {
            patch.confirmedParts = []
        }
        if forgetUpload {
            patch.uploadID = .some(nil)
            patch.eventID = .some(nil)
        }
        let item: TransferItem
        do {
            item = try await store.update(id, event: .stop(reason), patch, ifUploadID: ifUploadID)
        } catch TransferStoreError.staleUpload(let stale) {
            // The item moved on to another upload: its parts are not ours.
            throw TransferStoreError.staleUpload(stale)
        } catch {
            if cleanup { staging.removeAll(for: id) }
            throw error
        }
        // A full disk is asked again by itself, later; any other stop drops
        // a timed retry still pending.
        if reason == .regiaDiskFull {
            scheduleDiskFullRetry(id)
        } else {
            diskFullWaits[id] = nil
        }
        // A stopped item starts a new run when retried.
        forgetFailures(of: id)
        pollBudget[id] = nil
        notBefore[id] = nil
        closedSeen.remove(id)
        closedRechecks[id] = nil
        if cleanup { staging.removeAll(for: id) }
        return item
    }

    /// Stops an item for a regia error; a revocation stops everything.
    @discardableResult
    private func stopForError(_ id: UUID, _ error: MobileAPIError, ifUploadID: String? = nil) async throws
        -> TransferItem
    {
        if Self.isRevocation(error) {
            return try await revoked(id, answer: UploadRules.answer(for: error))
        }
        return try await stop(
            id, UploadRules.stopReason(for: error), answer: UploadRules.answer(for: error), ifUploadID: ifUploadID)
    }

    /// The phone is revoked (seen while working on `id`, whose lane is held):
    /// that item stops now, every token goes, the other items stop in a
    /// scheduled sweep (each in its own lane).
    @discardableResult
    private func revoked(_ id: UUID, answer: RegiaAnswer?) async throws -> TransferItem {
        if isShutDown, let current = try await store.item(id) { return current }
        revocationSeen(answer: answer)
        if let item = try await store.item(id), let uploadID = item.uploadID {
            await transport.cancel(uploadID: uploadID)
        }
        return try await stop(id, .pairingLost, answer: answer)
    }

    /// Revocation ends every upload token at once (PROTOCOL.md § 6): all are
    /// deleted now; every item that could still travel (to prepare, queued,
    /// sending, or waiting on a stop that clears by itself) stops with
    /// «pairing lost» in a scheduled sweep. A preparation running now is left
    /// to end; its item stops at its first send. Stops the videomaker must
    /// act on keep their own reason.
    private func revocationSeen(answer: RegiaAnswer?) {
        eventID = nil
        for uploadID in tokens.storedUploadIDs() {
            tokens.remove(for: uploadID)
        }
        guard !revocationSweepScheduled else { return }
        revocationSweepScheduled = true
        scheduler.schedule(after: .zero) { [self] in await stopAllForPairing(answer: answer) }
    }

    private func stopAllForPairing(answer: RegiaAnswer?) async {
        revocationSweepScheduled = false
        guard !isShutDown else { return }
        guard let listed = try? await store.items(in: [.toPrepare, .queued, .sending, .stopped]) else { return }
        for entry in listed where !preparingNow.contains(entry.id) {
            await enterLane(entry.id)
            await stopForPairing(entry.id, answer: answer)
            leaveLane(entry.id)
        }
    }

    /// One item of the sweep (lane held). The decision is taken on the item
    /// read in the lane, and `preparingNow` is checked again after the last
    /// suspension: a preparation started meanwhile is left to end.
    private func stopForPairing(_ id: UUID, answer: RegiaAnswer?) async {
        guard let item = try? await store.item(id), Self.travels(item), !preparingNow.contains(id) else { return }
        if let uploadID = item.uploadID {
            await transport.cancel(uploadID: uploadID)
            tokens.remove(for: uploadID)
        }
        guard !preparingNow.contains(id) else { return }
        _ = try? await stop(id, .pairingLost, answer: answer)
    }

    /// An item the revocation sweep stops.
    private static func travels(_ item: TransferItem) -> Bool {
        switch item.state {
        case .toPrepare, .queued, .sending: true
        case .stopped: item.stopReason?.clearsByItself == true
        case .preparing, .delivered, .cancelled: false
        }
    }

    static func isRevocation(_ error: MobileAPIError) -> Bool {
        guard case .api(let api) = error else { return false }
        return api.code == .deviceRevoked || api.code == .deviceUnknown
    }

    /// The caller was cancelled (iOS ended the wake) while a request of the
    /// opening travelled: its failure says nothing about the regia, so the
    /// item stays as it is (still «in coda») for the next pass. nil: not
    /// cancelled, the failure counts.
    private func leftAsItIs(_ id: UUID) async throws -> TransferItem? {
        guard Task.isCancelled else { return nil }
        return try await store.item(id)
    }

    /// The evening to upload into: cached, or read from `GET /me`.
    private func currentEvent() async -> Result<String, MobileAPIError> {
        if let eventID { return .success(eventID) }
        do {
            let me = try await server.me()
            guard let event = me.event else {
                return .failure(.api(APIError(httpStatus: 409, code: .noEventOpen, message: StopReason.noEventOpen.label)))
            }
            guard me.assigned else {
                return .failure(.api(APIError(httpStatus: 403, code: .notAssigned, message: StopReason.notAssigned.label)))
            }
            eventID = event.eventID
            return .success(event.eventID)
        } catch {
            return .failure(error)
        }
    }

    /// A preparation stopped from outside, not by the video or the disk.
    static func isInterruption(_ error: any Error) -> Bool {
        switch error {
        case ChunkSourceError.cancelled, PreparationError.source(.cancelled), is CancellationError: true
        default: false
        }
    }

    static func stopReason(forPreparation error: any Error) -> StopReason {
        switch error {
        case PreparationError.notEnoughSpace: return .phoneSpaceLow
        case PreparationError.source(.notOnDevice), ChunkSourceError.notOnDevice: return .originalInICloud
        case PreparationError.writeFailed, PreparationError.writerClosed: return .phoneStorageError
        default: return .originalUnavailable
        }
    }
}

/// What the regia was told when an item was cancelled.
public enum RegiaCancel: Sendable, Equatable {
    /// The item had no upload open on the regia.
    case nothingOpen
    /// The regia cancelled it (or had already closed it).
    case cancelled
    /// The regia had it all already: the item ends «consegnato».
    case alreadyDelivered
    /// The regia could not be told (no network, busy, the upload's evening
    /// closed): cancelled on the phone only.
    case notReached(uploadID: String)
}

/// A cancelled item and what the regia said.
public struct CancelOutcome: Sendable, Equatable {
    public let item: TransferItem
    public let regia: RegiaCancel

    public init(item: TransferItem, regia: RegiaCancel) {
        self.item = item
        self.regia = regia
    }
}
