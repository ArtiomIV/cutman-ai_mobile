import CutmanProtocol
import Foundation

/// Knobs of the queue.
public struct TransferConfiguration: Sendable {
    /// Part size of new uploads (a resumed upload imposes its own).
    public var partSize: Int64 = PartPlan.defaultPartSize
    /// Sends of one part before the item stops (per opening of the upload).
    public var maxPartAttempts = 3
    /// Wait before resending a failed part: `retryDelay * attempt`.
    public var retryDelay: Duration = .seconds(2)
    /// Wait between two `GET /uploads/{id}` while the regia verifies.
    public var statusPollInterval: Duration = .seconds(2)
    /// Polls in one go; then the item stays «in invio» and `resumeAfterLaunch`
    /// or `refresh` asks again later.
    public var maxStatusPolls = 60
    /// Items holding part files at once (ARCHITETTURA § 5.1: «prepara pochi
    /// video alla volta»).
    public var maxItemsWithParts = 2

    public init() {}
}

/// Waits; the tests inject one that returns at once.
public protocol Sleeper: Sendable {
    func sleep(for duration: Duration) async
}

public struct TaskSleeper: Sleeper {
    public init() {}

    public func sleep(for duration: Duration) async {
        try? await Task.sleep(for: duration)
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
            // The body stopped flowing for 30 s (PROTOCOL.md § 2): the Wi-Fi.
            case .requestTimeout: return .regiaUnreachable
            default:
                return api.statusClass == .serverError ? .regiaNotReady : .refused
            }
        }
    }

    /// The regia's sentence for an error, when it sent one.
    static func message(for error: MobileAPIError) -> String? {
        if case .api(let api) = error, api.bodyWasErrorShape { return api.message }
        return nil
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
/// - an upload belongs to the evening it was opened in (ARCHITETTURA § 6.2):
///   if the regia has another evening open, the item stops with
///   «serata cambiata», keeps its parts and resumes when that evening is open
///   again. Never reopened in the new evening by itself: that is
///   `resendInCurrentEvening`, the videomaker's choice.
public actor TransferCoordinator: PartEventSink {
    public let store: TransferStore
    private let server: any UploadServer
    private let transport: any PartTransport
    public let staging: StagingArea
    private let tokens: UploadTokenVault
    private let freeSpace: any FreeSpaceProbe
    private let sleeper: any Sleeper
    private let configuration: TransferConfiguration

    /// The evening of `GET /me`, until an answer says it changed.
    private var eventID: String?
    /// Sends of each part since the upload was (re)opened.
    private var attempts: [PartKey: Int] = [:]
    /// Items whose status is being polled now (one poll loop per item).
    private var polling: Set<UUID> = []
    /// Items whose parts are being written now, in this process.
    private var preparingNow: Set<UUID> = []
    /// Items whose upload is being opened now (one `POST /uploads` per item).
    private var opening: Set<UUID> = []
    private var attached = false

    private struct PartKey: Hashable {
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
        sleeper: any Sleeper = TaskSleeper(),
        configuration: TransferConfiguration = TransferConfiguration()
    ) {
        self.store = store
        self.server = server
        self.transport = transport
        self.staging = staging
        self.tokens = tokens
        self.freeSpace = freeSpace
        self.sleeper = sleeper
        self.configuration = configuration
    }

    /// Connects the transport's events to this queue and creates the staging
    /// folder. Call once at launch, before `resumeAfterLaunch`.
    ///
    /// Nothing runs by itself: the app drives the queue with `runOnce`
    /// (prepare and send), `retryWaiting` (waits that may have cleared) and
    /// `refresh` / `resumeAfterLaunch` (ask the regia again), e.g. on a timer
    /// while «modalità serata» is on and when the app comes back.
    public func attach() async {
        guard !attached else { return }
        attached = true
        // The staging folder exists and is excluded from backups.
        try? staging.prepareRoot()
        await transport.attach(self)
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
            try SpaceCheck.check(fileSize: item.expectedSize, at: staging.root, probe: freeSpace)
        } catch {
            return try await stop(id, .phoneSpaceLow, cleanup: true)
        }
        let file: PreparedFile
        do {
            let writer = try PartWriter(directory: staging.directory(for: id), partSize: item.partSize)
            do {
                try await source.read { chunk in try writer.append(chunk) }
                file = try writer.finish()
            } catch {
                writer.discard()
                throw error
            }
        } catch {
            return try await stop(id, Self.stopReason(forPreparation: error), cleanup: true)
        }
        if file.size > PartPlan.contractMaxFileSize {
            return try await stop(id, .fileTooLarge, cleanup: true)
        }
        var patch = TransferPatch()
        patch.size = file.size
        patch.sha256 = file.sha256
        patch.partSize = file.partSize
        patch.partHashes = file.parts.map(\.sha256)
        do {
            return try await store.update(id, event: .prepared, patch)
        } catch {
            // Cancelled while the parts were being written.
            staging.removeAll(for: id)
            throw error
        }
    }

    /// What follows the opening of an upload.
    private enum AfterOpen {
        case done(TransferItem)
        case poll
        case parts(Secret)
    }

    /// Opens (or resumes) the upload of a `queued` item and sends what the
    /// regia is missing. One opening per item at a time: a call that finds
    /// the item already opening returns it as it is.
    @discardableResult
    public func send(_ id: UUID) async throws -> TransferItem {
        guard !opening.contains(id) else {
            guard let item = try await store.item(id) else { throw TransferStoreError.notFound(id) }
            return item
        }
        opening.insert(id)
        let next: AfterOpen
        do {
            next = try await open(id)
            opening.remove(id)
        } catch {
            opening.remove(id)
            throw error
        }
        switch next {
        case .done(let item):
            return item
        case .poll:
            await pollStatus(id)
        case .parts(let token):
            await startParts(of: id, token: token)
        }
        guard let item = try await store.item(id) else { throw TransferStoreError.notFound(id) }
        return item
    }

    private func open(_ id: UUID) async throws -> AfterOpen {
        guard let item = try await store.item(id) else { throw TransferStoreError.notFound(id) }
        guard item.state == .queued, let size = item.size, let sha256 = item.sha256, let plan = item.plan else {
            throw TransferStoreError.illegal(IllegalTransition(from: item.state, event: .uploadOpened))
        }
        let onDisk = staging.existingParts(for: id)
        guard Set(item.missingParts).isSubset(of: onDisk) else {
            return .done(try await reprepare(id))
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
                return .done(
                    try await stop(id, UploadRules.stopReason(for: error), message: UploadRules.message(for: error)))
            }
            if let bound = item.eventID, bound != event {
                // Opened in another evening: it waits there, parts kept,
                // nothing opened in this one.
                return .done(try await stop(id, .eventChanged))
            }
            let request = UploadCreate(
                eventID: event, recordingID: item.recordingID, originalName: item.originalName, size: size,
                sha256: sha256, partSize: plan.partSize, partCount: plan.partCount)
            do {
                opened = try await server.openUpload(request)
                openedIn = event
                break
            } catch {
                if case .api(let api) = error, api.code == .eventChanged || api.code == .noEventOpen {
                    eventID = nil
                    if api.code == .eventChanged { continue }
                }
                return .done(
                    try await stop(id, UploadRules.stopReason(for: error), message: UploadRules.message(for: error)))
            }
        }
        guard let opened else {
            // The evening changed twice in a row: wait like for no evening.
            return .done(try await stop(id, .noEventOpen))
        }
        let upload = opened.upload

        if upload.status == .delivered {
            // «già ricevuto»: the regia has this recording already.
            var patch = TransferPatch()
            patch.uploadID = upload.uploadID
            patch.alreadyReceived = true
            patch.confirmedParts = Array(0..<plan.partCount)
            let delivered = try await store.update(id, event: .delivered, patch)
            staging.removeAll(for: id)
            tokens.remove(for: upload.uploadID)
            if let old = item.uploadID { tokens.remove(for: old) }
            return .done(delivered)
        }
        if upload.partSize != plan.partSize || upload.partCount != plan.partCount {
            // A resumed upload keeps its original part size: split again.
            var patch = TransferPatch()
            patch.partSize = upload.partSize
            patch.uploadID = upload.uploadID
            patch.eventID = openedIn
            staging.removeAll(for: id)
            return .done(try await store.update(id, event: .reprepare, patch))
        }
        attempts = attempts.filter { $0.key.uploadID != upload.uploadID }
        var patch = TransferPatch()
        patch.uploadID = upload.uploadID
        patch.eventID = openedIn
        patch.confirmedParts = upload.receivedParts
        let sending: TransferItem
        do {
            sending = try await store.update(id, event: .uploadOpened, patch)
        } catch {
            if let now = try? await store.item(id), now.state == .cancelled {
                // Cancelled while the upload was opening: cancel it on the
                // regia too, and keep no token for it.
                _ = try? await server.cancelUpload(uploadID: upload.uploadID)
                return .done(now)
            }
            throw error
        }
        // The token is saved only for an upload the item holds. Not fatal if
        // the Keychain refuses: reopening gives a new token.
        if let token = upload.uploadToken {
            try? tokens.save(token, for: upload.uploadID)
        }
        for index in upload.receivedParts {
            staging.removePart(for: id, index: index)
        }
        if upload.status == .verifying || sending.missingParts.isEmpty {
            return .poll
        } else if let token = upload.uploadToken {
            return .parts(token)
        } else {
            return .poll
        }
    }

    /// Cancels an item: on the regia too when an upload is open. A video the
    /// regia already delivered stays «consegnato».
    @discardableResult
    public func cancel(_ id: UUID) async throws -> TransferItem {
        guard let item = try await store.item(id) else { throw TransferStoreError.notFound(id) }
        guard !item.state.isFinal else { return item }
        if let uploadID = item.uploadID {
            await transport.cancel(uploadID: uploadID)
            do {
                _ = try await server.cancelUpload(uploadID: uploadID)
            } catch {
                if case .api(let api) = error, api.code == .uploadClosed,
                    let status = try? await server.uploadStatus(uploadID: uploadID), status.status == .delivered
                {
                    return try await finishDelivered(id, uploadID: uploadID, partCount: status.partCount)
                }
                // Otherwise (no network…) cancel on the phone anyway; the
                // regia's half upload stays until its operator cancels it.
            }
            tokens.remove(for: uploadID)
        }
        staging.removeAll(for: id)
        return try await store.update(id, event: .cancel)
    }

    /// «Riprova» on a stopped item: resume with the parts on the phone, or
    /// back to «da preparare» when they are gone.
    @discardableResult
    public func retry(_ id: UUID) async throws -> TransferItem {
        guard let item = try await store.item(id) else { throw TransferStoreError.notFound(id) }
        guard item.state == .stopped else { return item }
        let partsReady =
            item.plan != nil && Set(item.missingParts).isSubset(of: staging.existingParts(for: id))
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
        guard let item = try await store.item(id) else { throw TransferStoreError.notFound(id) }
        guard item.state == .stopped else {
            throw TransferStoreError.illegal(IllegalTransition(from: item.state, event: .retry))
        }
        if let uploadID = item.uploadID {
            await transport.cancel(uploadID: uploadID)
            tokens.remove(for: uploadID)
            attempts = attempts.filter { $0.key.uploadID != uploadID }
        }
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
        _ = try await store.update(id, event: .retry, patch)
        return try await send(id)
    }

    /// Retries every item stopped by a wait (no evening, not assigned, regia
    /// unreachable or busy) and sends it again.
    /// One item's error never holds the others back: it is skipped (its
    /// state already says what happened) and the pass goes on.
    public func retryWaiting() async throws {
        eventID = nil
        for item in try await store.items(in: [.stopped]) where item.stopReason?.clearsByItself == true {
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
    /// this process); uploads in flight ask the regia which parts it has and
    /// resend only the others; part folders and upload tokens left by items
    /// that no longer hold them are deleted.
    public func resumeAfterLaunch() async throws {
        for item in try await store.items(in: [.preparing]) where !preparingNow.contains(item.id) {
            _ = try? await reprepare(item.id)
        }
        for item in try await store.items(in: [.sending]) {
            await pollStatus(item.id)
        }
        // Tokens listed BEFORE reading the items: a token saved meanwhile
        // belongs to an upload an item already holds (saved after the item).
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
    /// back to the foreground).
    public func refresh(_ id: UUID) async {
        await pollStatus(id)
    }

    /// One pass of the queue for the app: prepares the oldest «da preparare»
    /// items while few items hold parts, and sends the «in coda» ones. An
    /// item that fails is skipped; the others still go.
    /// `source` gives the bytes of an item (nil: not readable now).
    public func runOnce(source: @Sendable (TransferItem) -> (any ChunkSource)?) async throws {
        var withParts = try await store.items(in: [.preparing, .queued, .sending]).count
        for item in try await store.items(in: [.toPrepare]) where withParts < configuration.maxItemsWithParts {
            guard let chunks = source(item) else {
                _ = try? await store.update(item.id, event: .stop(.originalUnavailable))
                continue
            }
            // One item's error never holds the others back.
            guard let prepared = try? await prepare(item.id, from: chunks) else { continue }
            if prepared.state == .queued { withParts += 1 }
        }
        for item in try await store.items(in: [.queued]) {
            _ = try? await send(item.id)
        }
    }

    // MARK: - Transport events

    public func handle(_ event: PartEvent) async {
        guard let item = try? await store.item(uploadID: event.uploadID), item.state == .sending else {
            // A late event of an upload that ended or was reopened.
            return
        }
        let key = PartKey(uploadID: event.uploadID, index: event.index)
        switch event.result {
        case .success(let received):
            attempts[key] = nil
            var patch = TransferPatch()
            patch.confirm = [event.index]
            guard let updated = try? await store.update(item.id, patch, ifUploadID: event.uploadID) else { return }
            staging.removePart(for: item.id, index: event.index)
            if received.status != .receiving || updated.missingParts.isEmpty {
                await pollStatus(item.id)
            }
        case .failure(let failure):
            await handleFailure(failure, item: item, key: key)
        }
    }

    private func handleFailure(_ failure: PartFailure, item: TransferItem, key: PartKey) async {
        switch failure {
        case .api(let api):
            switch api.code {
            case .uploadClosed:
                await pollStatus(item.id)
            case .tokenInvalid, .sessionExpired:
                // The upload token is not (or no longer) known: reopening the
                // upload (idempotent per recording) gives a new one. Parts
                // fail together: only the event that wins the move back to
                // «in coda» reopens; the others find the item moved and stop.
                guard (try? await store.update(item.id, event: .retry, ifUploadID: key.uploadID)) != nil else {
                    return
                }
                await transport.cancel(uploadID: key.uploadID)
                _ = try? await send(item.id)
            case .uploadNotFound:
                await uploadNotFound(item, uploadID: key.uploadID, sendAgain: true)
            case .deviceRevoked, .deviceUnknown:
                await stopEverything(.pairingLost, message: api.bodyWasErrorShape ? api.message : nil)
            case .partOutOfRange:
                // The regia's part count is not ours: write the parts again.
                await transport.cancel(uploadID: key.uploadID)
                _ = try? await stop(item.id, .uploadFailed, message: api.message, cleanup: true, ifUploadID: key.uploadID)
            case .checksumMismatch, .partSizeMismatch:
                await retryPart(item, key: key, exhausted: .uploadFailed)
            case .requestTimeout, .serverBusy:
                // Transient (PROTOCOL.md § 1-2): that part again, later and
                // later; spent, the item waits with a reason that clears by
                // itself, never a hard stop.
                await retryPart(
                    item, key: key, exhausted: api.code == .serverBusy ? .regiaNotReady : .regiaUnreachable)
            default:
                if api.statusClass == .serverError {
                    await retryPart(item, key: key, exhausted: .regiaNotReady)
                } else {
                    await transport.cancel(uploadID: key.uploadID)
                    _ = try? await stop(
                        item.id, UploadRules.stopReason(for: .api(api)),
                        message: api.bodyWasErrorShape ? api.message : nil, ifUploadID: key.uploadID)
                }
            }
        case .transport, .invalidResponse:
            await retryPart(item, key: key, exhausted: .regiaUnreachable)
        case .serverIdentityMismatch:
            await transport.cancel(uploadID: key.uploadID)
            _ = try? await stop(item.id, .serverIdentityChanged, ifUploadID: key.uploadID)
        case .fileUnreadable:
            await transport.cancel(uploadID: key.uploadID)
            _ = try? await reprepare(item.id)
        }
    }

    /// Sends one failed part again (only that one), or stops the item after
    /// `maxPartAttempts` sends.
    private func retryPart(_ item: TransferItem, key: PartKey, exhausted: StopReason) async {
        let sent = (attempts[key] ?? 1) + 1
        if sent > configuration.maxPartAttempts {
            attempts[key] = nil
            await transport.cancel(uploadID: key.uploadID)
            _ = try? await stop(item.id, exhausted, cleanup: exhausted.needsNewParts, ifUploadID: key.uploadID)
            return
        }
        attempts[key] = sent
        await sleeper.sleep(for: configuration.retryDelay * (sent - 1))
        guard let current = try? await store.item(item.id), current.state == .sending,
            current.uploadID == key.uploadID, !current.confirmedParts.contains(key.index),
            let part = partUpload(current, index: key.index)
        else { return }
        guard let token = tokens.token(for: key.uploadID) else {
            guard (try? await store.update(item.id, event: .retry, ifUploadID: key.uploadID)) != nil else { return }
            _ = try? await send(item.id)
            return
        }
        await transport.start([part], token: token)
    }

    // MARK: - Status

    /// Follows `GET /uploads/{id}` until the upload is final, parts are
    /// missing (they are resent), or the poll budget is spent.
    private func pollStatus(_ id: UUID) async {
        guard !polling.contains(id) else { return }
        polling.insert(id)
        defer { polling.remove(id) }
        for _ in 0..<configuration.maxStatusPolls {
            guard let item = try? await store.item(id), item.state == .sending, let uploadID = item.uploadID else {
                return
            }
            let status: UploadStatusOut
            do {
                status = try await server.uploadStatus(uploadID: uploadID)
            } catch {
                await statusFailed(item, error: error)
                return
            }
            switch status.status {
            // Every change below holds only while the item still has this
            // upload: a late answer about an upload it left changes nothing,
            // and the poll goes on with the upload the item holds now (its
            // own poll was skipped while this one was running).
            case .delivered:
                if (try? await finishDelivered(id, uploadID: uploadID, partCount: status.partCount)) == nil,
                    await movedOn(id, from: uploadID)
                {
                    continue
                }
                return
            case .failed:
                tokens.remove(for: uploadID)
                await transport.cancel(uploadID: uploadID)
                let message = status.reason.map { "La regia ha rifiutato il file (\($0.rawValue)): va rimandato." }
                if (try? await stop(
                    id, .uploadFailed, message: message, cleanup: true, forgetUpload: true, ifUploadID: uploadID)) == nil,
                    await movedOn(id, from: uploadID)
                {
                    continue
                }
                return
            case .cancelled:
                tokens.remove(for: uploadID)
                await transport.cancel(uploadID: uploadID)
                if (try? await stop(
                    id, .cancelledByRegia, cleanup: true, forgetUpload: true, ifUploadID: uploadID)) == nil,
                    await movedOn(id, from: uploadID)
                {
                    continue
                }
                return
            case .verifying, .receiving:
                var patch = TransferPatch()
                patch.confirm = status.receivedParts
                guard let updated = try? await store.update(id, patch, ifUploadID: uploadID) else {
                    if await movedOn(id, from: uploadID) { continue }
                    return
                }
                for index in status.receivedParts {
                    staging.removePart(for: id, index: index)
                }
                if status.status == .receiving && !updated.missingParts.isEmpty {
                    guard let token = tokens.token(for: uploadID) else {
                        guard (try? await store.update(id, event: .retry, ifUploadID: uploadID)) != nil else { return }
                        polling.remove(id)
                        _ = try? await send(id)
                        return
                    }
                    await startParts(of: id, token: token)
                    return
                }
                await sleeper.sleep(for: configuration.statusPollInterval)
            }
        }
    }

    /// True when the item is «in invio» with an upload other than `uploadID`.
    private func movedOn(_ id: UUID, from uploadID: String) async -> Bool {
        guard let now = try? await store.item(id), now.state == .sending, let current = now.uploadID else {
            return false
        }
        return current != uploadID
    }

    private func statusFailed(_ item: TransferItem, error: MobileAPIError) async {
        if case .api(let api) = error {
            switch api.code {
            case .uploadNotFound:
                if let uploadID = item.uploadID {
                    await uploadNotFound(item, uploadID: uploadID, sendAgain: false)
                }
                return
            case .deviceRevoked, .deviceUnknown:
                await stopEverything(.pairingLost, message: api.bodyWasErrorShape ? api.message : nil)
                return
            default:
                break
            }
        }
        if let uploadID = item.uploadID {
            await transport.cancel(uploadID: uploadID)
        }
        _ = try? await stop(
            item.id, UploadRules.stopReason(for: error), message: UploadRules.message(for: error),
            ifUploadID: item.uploadID)
    }

    /// `upload_not_found`: the evening open now does not know the upload.
    /// Opened in another evening, it is not lost: it waits there with its
    /// parts and confirmations («serata cambiata»). In the evening it was
    /// opened in, the regia lost it: back to «in coda» for a new upload
    /// (sent at once with `sendAgain`, else by the next `runOnce`).
    private func uploadNotFound(_ item: TransferItem, uploadID: String, sendAgain: Bool) async {
        await transport.cancel(uploadID: uploadID)
        eventID = nil
        switch await currentEvent() {
        case .failure(let error):
            var patch = TransferPatch()
            patch.stopMessage = UploadRules.message(for: error)
            _ = try? await store.update(
                item.id, event: .stop(UploadRules.stopReason(for: error)), patch, ifUploadID: uploadID)
        case .success(let open) where item.eventID != nil && item.eventID != open:
            _ = try? await store.update(item.id, event: .stop(.eventChanged), ifUploadID: uploadID)
        case .success:
            // Parts fail together: only the event that wins the move back to
            // «in coda» goes on; the others find the upload gone and stop.
            var patch = TransferPatch()
            patch.uploadID = .some(nil)
            patch.confirmedParts = []
            guard (try? await store.update(item.id, event: .retry, patch, ifUploadID: uploadID)) != nil else { return }
            tokens.remove(for: uploadID)
            attempts = attempts.filter { $0.key.uploadID != uploadID }
            if sendAgain {
                _ = try? await send(item.id)
            }
        }
    }

    // MARK: - Helpers

    /// Starts every missing part that the transport does not already hold.
    private func startParts(of id: UUID, token: Secret) async {
        guard let item = try? await store.item(id), item.state == .sending, let uploadID = item.uploadID else {
            return
        }
        let busy = await transport.inFlight(uploadID: uploadID)
        let wanted = item.missingParts.filter { !busy.contains($0) }
        var parts: [PartUpload] = []
        for index in wanted {
            guard let part = partUpload(item, index: index) else {
                // A part file is gone (storage cleaned up): write them again.
                await transport.cancel(uploadID: uploadID)
                _ = try? await reprepare(id)
                return
            }
            parts.append(part)
        }
        for part in parts {
            let key = PartKey(uploadID: uploadID, index: part.index)
            attempts[key] = attempts[key] ?? 1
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
        return PartUpload(uploadID: uploadID, index: index, fileURL: url, length: length, sha256: item.partHashes[index])
    }

    private func finishDelivered(_ id: UUID, uploadID: String, partCount: Int) async throws -> TransferItem {
        var patch = TransferPatch()
        patch.confirmedParts = Array(0..<partCount)
        let item = try await store.update(id, event: .delivered, patch, ifUploadID: uploadID)
        tokens.remove(for: uploadID)
        staging.removeAll(for: id)
        attempts = attempts.filter { $0.key.uploadID != uploadID }
        return item
    }

    private func reprepare(_ id: UUID) async throws -> TransferItem {
        staging.removeAll(for: id)
        return try await store.update(id, event: .reprepare)
    }

    /// Stops an item. `cleanup` deletes its parts; `forgetUpload` drops the
    /// upload the regia closed (failed, cancelled), so the next try opens a
    /// new one in the evening open then.
    /// With `ifUploadID`, only while the item still holds that upload.
    private func stop(
        _ id: UUID, _ reason: StopReason, message: String? = nil, cleanup: Bool = false, forgetUpload: Bool = false,
        ifUploadID: String? = nil
    ) async throws -> TransferItem {
        var patch = TransferPatch()
        patch.stopMessage = message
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
        if cleanup { staging.removeAll(for: id) }
        return item
    }

    /// Revoked phone: nothing can travel until it pairs again. Revocation
    /// ends every upload token at once (PROTOCOL.md § 6): all are deleted.
    private func stopEverything(_ reason: StopReason, message: String?) async {
        for uploadID in tokens.storedUploadIDs() {
            tokens.remove(for: uploadID)
        }
        guard let items = try? await store.items(in: [.queued, .sending]) else { return }
        for item in items {
            if let uploadID = item.uploadID {
                await transport.cancel(uploadID: uploadID)
            }
            _ = try? await stop(item.id, reason, message: message)
        }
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

    static func stopReason(forPreparation error: any Error) -> StopReason {
        switch error {
        case PreparationError.notEnoughSpace: return .phoneSpaceLow
        case PreparationError.source(.notOnDevice), ChunkSourceError.notOnDevice: return .originalInICloud
        case PreparationError.writeFailed, PreparationError.writerClosed: return .phoneStorageError
        default: return .originalUnavailable
        }
    }
}
