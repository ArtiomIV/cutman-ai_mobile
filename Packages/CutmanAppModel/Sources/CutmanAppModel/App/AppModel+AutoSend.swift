import CutmanTransfer
import Foundation

/// «Invio automatico» (ARCHITETTURA § 5.3). It is for the evening it was
/// turned on in, and it always starts from zero: only what is filmed while it
/// is on, in the gallery or with the app's camera, is queued by itself.
/// Turning it off queues nothing more; what is in the queue goes on.
extension AppModel {
    /// When it was turned on; `nil` when off.
    public var autoSendSince: Date? { autoSend.session?.since }

    /// Under the switch.
    public var autoSendDetail: String {
        if !usesRegia { return String(localized: "Per usarlo accendi «Usa la regia».") }
        if autoSend.session == nil, let ended = autoSend.ended { return ended.detail }
        // On without the gallery: the notice under it says so.
        return autoSend.session == nil
            ? String(localized: "I video nuovi restano in galleria: li invii tu")
            : String(localized: "Fino a fine serata, solo i video nuovi. Non chiudere l'app scorrendola via.")
    }

    /// With less than full access the gallery's new videos are not seen: only
    /// the app's recordings go by themselves.
    private var seesGallery: Bool { deps.videos.access() == .full }

    /// How long the regia is waited for before the phone queues by itself.
    static let eveningWait: Duration = .seconds(4)
    /// An answer of the regia (or its silence) counts for this long.
    static let eveningFreshFor: TimeInterval = 10

    // MARK: - The switch

    /// On also without the gallery: the app's recordings go by themselves.
    public func setAutoSend(_ on: Bool) async {
        endAutoSendIfOver()
        autoSendChoice += 1
        guard on else {
            await turnAutoSendOff()
            return
        }
        guard usesRegia else {
            toast.show(Self.regiaIsOff, .refused)
            return
        }
        // Already on: the instant it started from does not move.
        guard autoSend.session == nil else { return }
        let choice = autoSendChoice
        var access = deps.videos.access()
        if access == .notDetermined {
            access = await deps.videos.requestAccess()
        }
        // Turned off (or on again) while iOS was asking.
        guard choice == autoSendChoice, usesRegia else { return }
        libraryNotice = access == .full ? nil : .onlyTheApp
        let now = deps.now()
        var next = autoSend
        next.session = AutoSendSession(since: now, eventID: isEveningFresh(at: now) ? evening : nil)
        next.ended = nil
        autoSend = next
        startWatching()
        toast.show(
            access == .full
                ? String(localized: "Invio automatico acceso: partono solo i video registrati da adesso.")
                : String(localized: "Invio automatico acceso: partono solo i video registrati con l'app da adesso."), .done)
    }

    private func turnAutoSendOff() async {
        if closeAutoSend() {
            // What was filmed a moment ago and the watcher did not bring yet.
            await catchUpRecordings()
            // Turned on again meanwhile: that is what the screen says now.
            guard autoSend.session == nil else { return }
        }
        let waiting = ((try? await deps.store.items()) ?? []).filter(Self.goesOnByItself).count
        switch waiting {
        case 0: toast.show(String(localized: "Invio automatico spento."), .done)
        case 1: toast.show(String(localized: "Invio automatico spento. Finisco il video già in coda."), .done)
        default: toast.show(String(localized: "Invio automatico spento. Finisco i \(String(waiting)) video già in coda."), .done)
        }
    }

    /// Off, with the last look still to do.
    /// - Returns: whether it was on.
    @discardableResult
    func closeAutoSend() -> Bool {
        autoSendChoice += 1
        guard let session = autoSend.session else { return false }
        var next = autoSend
        next.session = nil
        next.closing.append(AutoSendWindow(since: session.since, until: deps.now(), eventID: session.eventID))
        autoSend = next
        stopWatching()
        return true
    }

    /// Still to be sent, without the user doing anything.
    nonisolated static func goesOnByItself(_ item: TransferItem) -> Bool {
        switch item.state {
        case .toPrepare, .preparing, .queued, .sending: true
        case .stopped: item.stopReason?.clearsByItself == true
        case .delivered, .cancelled: false
        }
    }

    // MARK: - Its end

    /// 18 hours have passed.
    func endAutoSendIfOver() {
        let now = deps.now()
        if let session = autoSend.session, now.timeIntervalSince(session.since) >= AutoSendSession.lifetime {
            endAutoSend(.timeUp)
        }
        if autoSend.closing.contains(where: { now.timeIntervalSince($0.since) >= AutoSendSession.lifetime }) {
            autoSend.closing.removeAll { now.timeIntervalSince($0.since) >= AutoSendSession.lifetime }
        }
    }

    /// The regia answered `/me`. No evening open is not another evening: the
    /// regia restarting must not turn the switch off in the middle of one.
    func regiaSaid(eventID: String?) {
        evening = eventID
        eveningAskedAt = deps.now()
        eveningIsKnown = true
        guard let eventID else { return }
        if autoSend.closing.contains(where: { ($0.eventID ?? eventID) != eventID }) {
            autoSend.closing.removeAll { ($0.eventID ?? eventID) != eventID }
        }
        guard let session = autoSend.session else { return }
        if session.eventID == nil {
            autoSend.session?.eventID = eventID
        } else if session.eventID != eventID {
            endAutoSend(.eveningChanged)
        }
    }

    /// The regia did not say its evening (no answer, an error).
    func regiaDidNotSay() {
        eveningAskedAt = deps.now()
        eveningIsKnown = false
    }

    private func isEveningFresh(at now: Date) -> Bool {
        eveningIsKnown && wasEveningAsked(at: now)
    }

    private func wasEveningAsked(at now: Date) -> Bool {
        guard let asked = eveningAskedAt else { return false }
        return abs(now.timeIntervalSince(asked)) < Self.eveningFreshFor
    }

    func endAutoSend(_ why: AutoSendEnd) {
        autoSend = AutoSendState(ended: why)
        stopWatching()
        sayOnce(.autoSendEnded(why))
    }

    /// Before anything is queued by itself: is it still that evening? With
    /// the regia silent only the 18 hours count.
    func confirmEvening() async {
        endAutoSendIfOver()
        guard autoSend.session != nil || !autoSend.closing.isEmpty, runtime != nil,
            !wasEveningAsked(at: deps.now())
        else { return }
        if eveningCheck == nil {
            eveningCheck = Task {
                await self.checkRegia()
                self.eveningCheck = nil
            }
        }
        let clock = ContinuousClock()
        let end = clock.now + Self.eveningWait
        while eveningCheck != nil, !wasEveningAsked(at: deps.now()) {
            guard !Task.isCancelled else { return }
            guard clock.now < end else {
                // Silent: the next recordings do not wait for it again.
                regiaDidNotSay()
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: - What it queues

    /// Whether a gallery video may be queued by itself, now.
    func isFilmedWhileOn(_ created: Date?) -> Bool {
        endAutoSendIfOver()
        guard let created else { return false }
        if let session = autoSend.session, created >= session.since { return true }
        return autoSend.closing.contains { $0.since <= created && created <= $0.until }
    }

    /// Catching up: every video filmed while «Invio automatico» was on that
    /// is not in the queue (nor taken out by the user) is queued now. The
    /// library is looked at whole (not only its changes): what was recorded
    /// while the app was suspended or killed is found.
    /// - Returns: how many were queued.
    @discardableResult
    public func catchUpRecordings() async -> Int {
        await queueCameraRecordings()
        guard autoSend.session != nil || !autoSend.closing.isEmpty, seesGallery else { return 0 }
        await confirmEvening()
        // A cancelled wake did not wait for the regia: the next one looks.
        guard !Task.isCancelled else { return 0 }
        let closing = autoSend.closing
        guard let since = (closing.map(\.since) + [autoSend.session?.since].compactMap { $0 }).min() else { return 0 }
        // The store read ONCE per catch-up (not once per recording).
        var present = await recordingsInTheStore()
        var queued = 0
        for new in deps.videos.recordings(since: since) {
            if await autoEnqueue(new, present: present) {
                queued += 1
                present.insert(new.recordingID)
            }
        }
        if !closing.isEmpty { autoSend.closing.removeAll { closing.contains($0) } }
        if queued > 0 { await reloadItems() }
        return queued
    }

    func startWatching() {
        watch?.cancel()
        guard let since = autoSend.session?.since, seesGallery else { return }
        let stream = deps.videos.newRecordings(since: since)
        watch = Task { [weak self] in
            for await new in stream {
                guard let self, !Task.isCancelled else { return }
                await self.autoEnqueue(new)
            }
        }
    }

    func stopWatching() {
        watch?.cancel()
        watch = nil
    }

    /// One new recording from the watcher.
    private func autoEnqueue(_ new: NewTransfer) async {
        await confirmEvening()
        // Asked of the store itself, not of `items` (read a second ago):
        // a video already in the queue is never announced again.
        let present = await recordingsInTheStore()
        guard await autoEnqueue(new, present: present) else { return }
        await reloadItems()
    }

    /// Every recording the store has a row for, in ANY state: a cancelled
    /// row (taken out, its removal not finished) counts too, so «Invio
    /// automatico» never brings it back by itself.
    func recordingsInTheStore() async -> Set<String> {
        Set(((try? await deps.store.items()) ?? []).map(\.recordingID))
    }

    /// Queues `new` unless it is in `present` or taken out by the user, and
    /// only if it was filmed while the switch was on. Decided
    /// here, right before queueing: the switch or the list may have changed
    /// during the awaits before.
    /// - Returns: whether the video was queued now.
    func autoEnqueue(_ new: NewTransfer, present: Set<String>) async -> Bool {
        guard !present.contains(new.recordingID),
            CameraRecordingID.isCamera(new.recordingID)
                ? isRecordedWhileOn(startedAt: new.creationDate) : isFilmedWhileOn(new.creationDate),
            !deps.preferences.dismissedRecordings.contains(new.recordingID)
        else { return false }
        do {
            _ = try await engine.enqueue(new)
        } catch {
            toast.show(String(localized: "Nuovo video non messo in coda: \(new.originalName)"), .refused)
            return false
        }
        if deps.preferences.dismissedRecordings.contains(new.recordingID) {
            // Taken out while it was being queued: it goes again.
            if let row = try? await deps.store.items().first(where: {
                $0.recordingID == new.recordingID && $0.state != .cancelled
            }) {
                _ = try? await engine.cancel(row.id)
                try? await deps.store.remove(row.id)
            }
            return false
        }
        toast.show(String(localized: "Nuovo video in coda: \(new.originalName)"), .done)
        return true
    }

    // MARK: - «Togli dalla coda»

    /// Queued by «Invio automatico» and not delivered. Never a recording of
    /// the app's camera, never one picked by hand.
    private static func isAutomaticGalleryVideo(_ item: TransferItem) -> Bool {
        item.automatic && !CameraRecordingID.isCamera(item.recordingID) && item.state != .delivered
    }

    /// The rows «Togli dalla coda» takes out (it is offered when there are any).
    public var automaticVideos: [TransferItem] {
        items.filter { Self.isAutomaticGalleryVideo($0) && $0.state != .cancelled }
    }

    public func askToRemoveAutomatic() {
        let ids = automaticVideos.map(\.id)
        guard !ids.isEmpty else { return }
        pendingAutomaticRemoval = AutomaticRemovalQuestion(ids: ids)
    }

    /// Confirmed: the videos the question counted, and only those.
    public func removeAutomatic(_ question: AutomaticRemovalQuestion) async {
        pendingAutomaticRemoval = nil
        let ids = Set(question.ids).subtracting(busy)
        let rows = automaticVideos.filter { ids.contains($0.id) }
        guard !rows.isEmpty else {
            toast.show(String(localized: "Nessun video da togliere: la coda è già cambiata."), .done)
            return
        }
        toast.show(rows.count == 1
                ? String(localized: "Tolgo il video dalla coda…")
                : String(localized: "Tolgo \(String(rows.count)) video dalla coda…"), .working)
        busy.formUnion(rows.map(\.id))
        defer { busy.subtract(rows.map(\.id)) }
        dismiss(rows)
        var removed = 0
        var delivered = 0
        var failed = 0
        // Silent for one: the others do not each wait for it.
        var isSilent = false
        for row in rows {
            do {
                let regia = try await isSilent ? engine.cancelOnPhone(row.id).regia : engine.cancel(row.id).regia
                if case .notReached(let uploadID) = regia {
                    isSilent = true
                    tellLater(uploadID)
                }
                try await deps.store.remove(row.id)
                if regia == .alreadyDelivered { delivered += 1 } else { removed += 1 }
            } catch {
                failed += 1
            }
        }
        await reloadItems()
        var said: [String] = []
        if removed == 1 { said.append(String(localized: "Tolto dalla coda 1 video: è ancora nella galleria del telefono.")) }
        if removed > 1 { said.append(String(localized: "Tolti dalla coda \(String(removed)) video: sono ancora nella galleria del telefono.")) }
        if delivered == 1 { said.append(String(localized: "1 era già arrivato in regia.")) }
        if delivered > 1 { said.append(String(localized: "\(String(delivered)) erano già arrivati in regia.")) }
        if failed == 1 { said.append(String(localized: "1 non si è potuto togliere: riprova.")) }
        if failed > 1 { said.append(String(localized: "\(String(failed)) non si sono potuti togliere: riprova.")) }
        toast.show(said.joined(separator: " "), failed > 0 ? .refused : .done)
    }

    /// FIRST: «Invio automatico» must never bring them back, whatever happens
    /// after this.
    private func dismiss(_ rows: [TransferItem]) {
        deps.preferences.dismissedRecordings.formUnion(rows.map(\.recordingID))
    }

    /// An upload to cancel on the regia when it answers.
    func tellLater(_ uploadID: String) {
        guard let record else { return }
        deps.preferences.addPendingCancel(
            PendingCancel(uploadID: uploadID, registration: record.sessionTokenKey, since: deps.now()))
    }

    // MARK: - The queue of an older version

    /// Once per phone, before the queue moves: the older version queued
    /// private videos by itself. They leave the queue (never the gallery),
    /// their parts on the way are stopped, the regia is told when it
    /// answers. Nothing here waits for the network. Cut short, it goes on
    /// at the next launch, again before anything is sent.
    func cleanOldQueue(using engine: any QueueEngine) async {
        var cleanup = deps.preferences.oldQueueCleanup ?? OldQueueCleanup(found: 0, isDone: false)
        guard !cleanup.isDone else { return }
        guard let all = try? await deps.store.items() else { return }
        let rows = all.filter(Self.isAutomaticGalleryVideo)
        cleanup.found = max(cleanup.found, rows.count)
        deps.preferences.oldQueueCleanup = cleanup
        dismiss(rows)
        var isClean = true
        for row in rows {
            do {
                if row.state != .cancelled {
                    // Written before the row forgets its upload.
                    if let uploadID = row.uploadID { tellLater(uploadID) }
                    _ = try await engine.cancelOnPhone(row.id)
                }
                try await deps.store.remove(row.id)
            } catch {
                isClean = false
            }
        }
        guard isClean else { return }
        var said: [Unsaid] = cleanup.found > 0 ? [.oldQueueCleaned(cleanup.found)] : []
        if deps.preferences.oldAutoSendSince != nil {
            autoSend = AutoSendState(ended: .oldVersion)
            if said.isEmpty { said.append(.autoSendEnded(.oldVersion)) }
        }
        said.forEach(sayOnce)
        cleanup.isDone = true
        deps.preferences.oldQueueCleanup = cleanup
        deps.preferences.oldAutoSendSince = nil
    }

    // MARK: - Said once

    /// Said now, or when the user is looking again.
    func sayOnce(_ news: Unsaid) {
        if !deps.preferences.news.contains(news) { deps.preferences.news.append(news) }
        sayWaiting()
    }

    func sayWaiting() {
        guard isActive else { return }
        let waiting = deps.preferences.unsaid
        guard !waiting.isEmpty else { return }
        deps.preferences.news = []
        deps.preferences.oldUnsaid = []
        waiting.forEach { toast.announce($0) }
    }
}
