import CutmanProtocol
import CutmanTransfer
import Foundation
import Observation

/// How often the foreground loops run. Each is its own task and never
/// overlaps itself: a slow pass (preparing a copy) never freezes the list,
/// the bars or the pill.
public struct LoopTiming: Sendable {
    public var reload: Duration
    public var run: Duration
    public var check: Duration
    public var retry: Duration

    public init(reload: Duration, run: Duration, check: Duration, retry: Duration) {
        self.reload = reload
        self.run = run
        self.check = check
        self.retry = retry
    }

    public static let standard = LoopTiming(
        reload: .seconds(1), run: .seconds(3), check: .seconds(5), retry: .seconds(10))
}

/// «Togli» on a video half sent: asked before it is removed.
public struct RemovalQuestion: Sendable, Hashable, Identifiable {
    public let id: UUID
    public let text: String
    /// Saying yes also deletes the only copy of a camera recording.
    public var deletesVideo = false
}

/// Everything the four screens show and do. The views only read it and call
/// it; every rule (what a state says, when the queue runs, what «Scollega»
/// deletes) is here, testable without a device.
@MainActor
@Observable
public final class AppModel {
    // MARK: Screens
    /// Over the camera; `nil` = the camera alone.
    public var sheet: AppSheet?
    public private(set) var record: PairingRecord?
    public internal(set) var connection: ConnectionStatus
    /// «Usa la regia» (AppModel+Regia.swift); every change is saved.
    public internal(set) var usesRegia: Bool {
        didSet { deps.preferences.usesRegia = usesRegia }
    }
    /// The queue, newest first, without cancelled items.
    public private(set) var items: [TransferItem] = []
    public private(set) var eventNames: [String: String]
    public let pairing: PairingFlow
    public let toast: ToastCenter

    // Scanner (N4, second phone).
    public var isScannerOpen = false
    /// «Questo non è un QR di CutManAI», and the other refusals.
    public var scannerMessage: String?
    /// The paired regia's hotspot, when its QR named one (Keychain only).
    public private(set) var regiaHotspot: HotspotNetwork?
    public var cameraState: CameraState

    // Video (N5, first phone).
    /// «Invio automatico» (AppModel+AutoSend.swift); every change is saved.
    var autoSend: AutoSendState {
        didSet {
            deps.preferences.autoSend = autoSend
            if autoSend.session == nil, libraryNotice == .onlyTheApp { libraryNotice = nil }
        }
    }
    public var libraryNotice: LibraryNotice?

    // Invii.
    /// «Togli» on a row with an upload open on the regia: the question shown.
    public var pendingRemoval: RemovalQuestion?
    /// «Togli dalla coda» (every automatic video at once): the question shown.
    public var pendingAutomaticRemoval: AutomaticRemovalQuestion?

    // Impostazioni (N6).
    public var isEveningMode = false
    public private(set) var stagingBytes: Int64 = 0
    public var isConfirmingUnpair = false
    /// «Scollega» is running: its button waits.
    public private(set) var isUnpairing = false

    // Camera.
    /// Preparing and sending wait: the phone is hot while the camera works.
    public private(set) var isSendingPausedForHeat = false
    /// Set by the camera. Until it ends the app never leaves the camera by
    /// itself: what would do so waits, and is said.
    public var isCameraRecording = false {
        didSet {
            guard !isCameraRecording, let message = scanAfterRecording else { return }
            scanAgain(message)
        }
    }
    /// The scanner to open when the recording ends, with its message.
    @ObservationIgnored private var scanAfterRecording: String?

    /// Rows with an action running (their buttons wait).
    public internal(set) var busy: Set<UUID> = []

    // MARK: Plumbing
    @ObservationIgnored let deps: AppDependencies
    @ObservationIgnored private(set) var runtime: PairedRuntime?
    /// Changes with every runtime: an answer asked by an older one is ignored.
    @ObservationIgnored private var runtimeID = UUID()
    @ObservationIgnored private let offline: OfflineEngine
    @ObservationIgnored private var loops: [Task<Void, Never>] = []
    @ObservationIgnored var watch: Task<Void, Never>?
    @ObservationIgnored private var debouncer = ScanDebouncer()
    @ObservationIgnored private(set) var isActive = true
    @ObservationIgnored private var started = false
    /// The saved pairing could not be read (Keychain locked): asked again.
    @ObservationIgnored private var recordUnreadable = false
    var isRecordUnreadable: Bool { recordUnreadable }
    /// The runtime could not be built for a passing reason: built again.
    @ObservationIgnored private var runtimePending = false
    /// `/me` without an answer in a row: past `failoverAfter`, the other
    /// saved addresses are tried.
    @ObservationIgnored private var unreachableInARow = 0
    @ObservationIgnored private var lastCancelFlush: Date?

    /// The unpairings being told to the regia, one run at a time.
    @ObservationIgnored private var unpairRun: Task<Void, Never>?
    /// The background wake running now (`backgroundWake`).
    @ObservationIgnored private var wakeRun: Task<Void, Never>?
    /// Which wake `wakeRun` is (a finished run clears only its own).
    @ObservationIgnored private var wakeGeneration = 0
    /// When `wakeRun` started (`deps.now`): a run older than any grant of
    /// iOS is stale, never joined.
    @ObservationIgnored private var wakeStartedAt: Date?

    /// The passes of the queue running now (`runPass`).
    @ObservationIgnored private var passes: [UUID: Task<Void, Never>] = [:]
    /// «Usa la regia» taking effect: one change after the other.
    @ObservationIgnored var regiaChange: Task<Void, Never>?
    /// The heat pause reaching the transports: one change after the other.
    @ObservationIgnored private var pauseChange: Task<Void, Never>?

    /// The regia's evening as `/me` last said it, and when it was asked.
    @ObservationIgnored var evening: String?
    @ObservationIgnored var eveningIsKnown = false
    @ObservationIgnored var eveningAskedAt: Date?
    /// The `/me` a catch-up waits for (`confirmEvening`).
    @ObservationIgnored var eveningCheck: Task<Void, Never>?
    /// Changes at every touch of the switch: iOS's question about the library
    /// may be answered after another touch.
    @ObservationIgnored var autoSendChoice = 0

    static let failoverAfter = 3
    static let cancelFlushInterval: TimeInterval = 60

    private var records: PairingRecordStore { PairingRecordStore(store: deps.secrets) }
    var engine: any QueueEngine { runtime?.engine ?? (offline as any QueueEngine) }

    /// - Parameters:
    ///   - sheet: the one open at launch; by default none, unless «Usa la
    ///     regia» is on and there is no regia yet.
    public init(
        dependencies: AppDependencies, sheet: AppSheet? = nil, pairingPhase: PairingPhase = .idle,
        cameraState: CameraState = .checking
    ) {
        deps = dependencies
        offline = OfflineEngine(store: dependencies.store, staging: dependencies.staging)
        var saved: PairingRecord?
        do {
            saved = try PairingRecordStore(store: dependencies.secrets).loadChecked()
        } catch {
            // Not «not paired»: the Keychain could not be read yet.
            recordUnreadable = true
        }
        record = saved
        // Never chosen: a phone that was never paired is only a camera. One
        // that still has to tell a regia goodbye was.
        // (Not readable yet: decided when it is, `readRecordAgain`.)
        let chosen = dependencies.preferences.usesRegia
        let wasPaired = saved != nil || !PendingUnpairStore(store: dependencies.secrets).all().isEmpty
        let uses = chosen ?? (wasPaired || recordUnreadable)
        if wasPaired { dependencies.preferences.usesRegia = uses }
        usesRegia = uses
        connection = !uses ? .off : saved == nil && !recordUnreadable ? .notPaired : .checking
        self.sheet = sheet ?? (saved == nil && !recordUnreadable && uses ? .connections : nil)
        eventNames = dependencies.preferences.eventNames
        autoSend = dependencies.preferences.autoSend ?? AutoSendState()
        toast = ToastCenter()
        self.cameraState = cameraState
        let makeService = dependencies.makePairingService
        let secrets = dependencies.secrets
        let keyPreferences = dependencies.preferences
        pairing = PairingFlow(
            service: LazyPairingService(make: {
                // A key «Scollega» could not delete is never paired again.
                try RetiredDeviceKey.deleteIfStill(in: secrets, preferences: keyPreferences)
                return try makeService()
            }), phase: pairingPhase,
            hotspot: dependencies.hotspot, now: dependencies.now)
        regiaHotspot = saved.flatMap { HotspotCredentialStore(store: dependencies.secrets).network(pin: $0.spkiPin) }
        let preferences = dependencies.preferences
        pairing.onAccepted = { [weak self] record in
            await self?.paired(record) ?? false
        }
        pairing.onRegiaReached = { preferences.regiaReached = true }
        pairing.isFirstContact = { !preferences.regiaReached }
        pairing.beforeRequest = { [weak self] invite in
            guard let self else { return }
            await self.finishUnpairing(before: invite, trigger: .user)
        }
        // The hotspot's join loop looks again every few seconds: those looks
        // are events, never a burst of `DELETE /me` (a network that changed
        // goes through `beforeRequest`, at once).
        pairing.beforeRequestAgain = { [weak self] invite in
            guard let self else { return }
            await self.finishUnpairing(before: invite, trigger: .event)
        }
        pairing.onNetworkKnown = { [weak self] network, pin in
            self?.keepHotspot(network, pin: pin)
        }
        pairing.onScanAgain = { [weak self] message in
            self?.scanAgain(message)
        }
    }

    // MARK: - Life cycle

    /// At launch: the session of the saved pairing, the queue resumed, the
    /// list read, then «Invio automatico» and the loops while the app is in
    /// the foreground. `loop: false` for tests.
    public func start(loop: Bool = true, timing: LoopTiming = .standard) async {
        guard !started else { return }
        started = true
        // Killed while it was being turned off.
        if !usesRegia { closeAutoSend() }
        endAutoSendIfOver()
        if let record {
            await openRuntime(record)
        } else if !recordUnreadable {
            await cleanOldQueue(using: offline)
        }
        await queueCameraRecordings()
        // Also asks the regia its evening, before anything is queued by itself.
        await refresh()
        // PROTOCOL.md § 11.5: an unpairing still to tell the regia, at every launch.
        await retryUnpairings(force: true)
        // After the first read of the list: what the watcher finds at start
        // is compared with the queue as it is, not with an empty one.
        startWatching()
        if loop {
            startLoops(timing)
        }
        sayWaiting()
    }

    /// Stops the loops and the watcher (tests; the app never stops).
    public func stop() {
        loops.forEach { $0.cancel() }
        loops = []
        watch?.cancel()
        watch = nil
    }

    /// The scene became active or went to the background.
    public func setActive(_ active: Bool) {
        let wasActive = isActive
        isActive = active
        // In the background the camera is closed and says nothing more about
        // the heat: a pause left on would hold the queue for good.
        if !active { changeHeatPause(to: false) }
        if active && !wasActive {
            pairing.networkMayHaveChanged()
            endAutoSendIfOver()
            // Not started yet: `start` says it, after the old queue is cleaned.
            if started {
                sayWaiting()
                // The full access may have come meanwhile.
                if watch == nil { startWatching() }
            }
            Task {
                await engine.foreground()
                await catchUpRecordings()
                await refresh()
                await retryUnpairings(force: true)
            }
        }
    }

    /// iOS gave the app time while it is not on screen (T16.13): a wake of
    /// the background session, a background refresh, the seconds after the
    /// user left. The queue opens if it is not yet, the recordings made
    /// meanwhile are queued, the waits that may have cleared are retried,
    /// then ONE pass prepares and opens what it can
    /// and hands the parts to the background session (which sends them on
    /// while the app sleeps). The loops stay off until the foreground.
    ///
    /// Cancelling the caller (iOS ends the time it gave) cancels the run:
    /// the preparation stops at once keeping its parts, the catch-up ends,
    /// and the next wake goes on from there. A joiner's cancel cancels the
    /// shared run too (iOS ends both grants at once in practice; the work
    /// resumes at the next wake).
    ///
    /// `timeLeft`: what is left of the time iOS gave (its grant); the
    /// catch-up never runs past it.
    public func backgroundWake(timeLeft: (@MainActor @Sendable () -> Duration)? = nil) async {
        // Single flight: a wake that comes while one runs joins it (iOS may
        // wake the app for its session and for a refresh at once). A run
        // already cancelled, or older than any grant (its own time ended
        // without the cancel reaching it), is let end, then a new one starts.
        while let running = wakeRun {
            if let started = wakeStartedAt, abs(deps.now().timeIntervalSince(started)) > Self.wakeStaleAfter {
                running.cancel()
            }
            if !running.isCancelled {
                await withTaskCancellationHandler {
                    await running.value
                } onCancel: {
                    running.cancel()
                }
                return
            }
            await running.value
        }
        wakeGeneration += 1
        let mine = wakeGeneration
        // Cleared by the run itself, in the same step as its end: a wake
        // that comes after never joins a run that is over.
        let run = Task {
            await self.oneBackgroundWake(timeLeft: timeLeft)
            if self.wakeGeneration == mine { self.wakeRun = nil }
        }
        wakeRun = run
        wakeStartedAt = deps.now()
        await withTaskCancellationHandler {
            await run.value
        } onCancel: {
            run.cancel()
        }
    }

    /// How long one background wake may take: iOS gives about 30 s (a
    /// refresh, `beginBackgroundTask`, a wake of the background session).
    public static let wakeBudget: Duration = .seconds(25)
    /// The least time the catch-up of a wake gets, within the grant.
    public static let wakeCatchUpFloor: Duration = .seconds(5)
    /// Kept free at the end of iOS's grant (the wake's last writes).
    public static let wakeGrantMargin: Duration = .seconds(2)
    /// A wake still running this long after it started is stale (seconds).
    nonisolated static let wakeStaleAfter: TimeInterval = 60

    private func oneBackgroundWake(timeLeft: (@MainActor @Sendable () -> Duration)?) async {
        let started = ContinuousClock.now
        await start(loop: true)
        // The parts a pause held are given back to iOS within this time.
        await pauseChange?.value
        await catchUpRecordings()
        if let runtime {
            // The waits that may have cleared (evening opened…), then the pass.
            await runtime.engine.retryWaiting()
            await runPass()
            // The uploads iOS left with nothing travelling: asked, resent,
            // followed to «consegnato», in the time left; at least
            // `wakeCatchUpFloor` (a long pass must not skip it), but never
            // past what is left of iOS's grant.
            if !Task.isCancelled {
                var left = max(Self.wakeBudget - (ContinuousClock.now - started), Self.wakeCatchUpFloor)
                if let timeLeft { left = min(left, timeLeft() - Self.wakeGrantMargin) }
                if left > .zero { await runtime.engine.catchUpSending(within: left) }
            }
        }
        await reloadItems()
    }

    /// Under «Invio automatico»: iOS never wakes an app the user swiped
    /// away (T16.13).


    @discardableResult
    func queue(_ ready: [NewTransfer]) async -> Int {
        guard !ready.isEmpty else { return 0 }
        var present = await recordingsInTheStore()
        var queued = 0
        for new in ready where await autoEnqueue(new, present: present) {
            queued += 1
            present.insert(new.recordingID)
        }
        if queued > 0 { await reloadItems() }
        return queued
    }

    /// The Wi-Fi changed (the app's network monitor): the regia may be
    /// reachable now.
    public func networkChanged() {
        pairing.networkMayHaveChanged()
        Task { await retryUnpairings(force: true) }
    }

    // MARK: - The camera's heat (T16.18)

    /// The camera asks for it while the phone is hot, and takes it back. A
    /// preparation stops too (the parts it wrote stay); recording and
    /// choosing videos go on. Refused in the background: `setActive(false)`
    /// ends a pause, so the camera asks again when it opens again.
    public func setSendingPausedForHeat(_ paused: Bool) async {
        changeHeatPause(to: paused && isActive)
        await pauseChange?.value
    }

    private func changeHeatPause(to paused: Bool) {
        guard paused != isSendingPausedForHeat else { return }
        isSendingPausedForHeat = paused
        if paused { cutPasses() }
        let previous = pauseChange
        pauseChange = Task {
            await previous?.value
            // The value now, not then: a late step never brings back an old one.
            await self.deps.sendingPause.set(self.isSendingPausedForHeat)
        }
        // Soon, not at the loop's next turn; in the background the wake does it.
        if !paused, isActive, started { Task { await self.runPass() } }
    }

    func cutPasses() {
        passes.values.forEach { $0.cancel() }
    }

    func passesEnded() async {
        for pass in passes.values { await pass.value }
    }

    /// One pass of the queue, unless the phone is hot. The caller's cancel
    /// ends it, and so does a heat pause.
    private func runPass() async {
        // One cut short a moment ago would refuse this one until it has ended.
        while !isSendingPausedForHeat, let ending = passes.values.first(where: \.isCancelled) {
            await ending.value
        }
        guard !isSendingPausedForHeat, !Task.isCancelled, let runtime else { return }
        let id = UUID()
        let videos = deps.videos
        let pass = Task {
            await runtime.engine.runOnce(source: videos)
            self.passes[id] = nil
        }
        passes[id] = pass
        await withTaskCancellationHandler {
            await pass.value
        } onCancel: {
            pass.cancel()
        }
    }

    // MARK: - The regia's hotspot (T16.22)

    /// How long a copied hotspot password stays on the pasteboard.
    public static let passwordPasteLifetime: TimeInterval = 120

    /// Only the regia paired now keeps its hotspot; a QR without one
    /// forgets the old one.
    private func keepHotspot(_ network: HotspotNetwork?, pin: String) {
        let store = HotspotCredentialStore(store: deps.secrets)
        store.deleteAll()
        regiaHotspot = nil
        guard let network else { return }
        do {
            try store.save(network, pin: pin)
            regiaHotspot = network
        } catch {
            // Not kept: «Collegati all'hotspot della regia» is simply not offered.
        }
    }

    /// «Copia password» while joining by hand: the password of the network
    /// being joined (the QR just scanned), never another one. This device
    /// only, gone after `passwordPasteLifetime`.
    public func copyJoiningPassword() async {
        await copy(pairing.passwordToJoinByHand)
    }

    /// «Copia password» on «Connessioni»: the paired regia's hotspot.
    public func copyRegiaHotspotPassword() async {
        await copy(regiaHotspot?.passphrase)
    }

    private func copy(_ password: Secret?) async {
        guard let password else {
            toast.show(String(localized: "Nessuna password da copiare: inquadra di nuovo il QR della regia."), .refused)
            return
        }
        await deps.pasteboard.copy(password, expiresAfter: Self.passwordPasteLifetime)
        toast.show(String(localized: "Password copiata: incollala in Impostazioni › Wi-Fi. Fra 2 minuti si cancella."), .done)
    }

    /// The networks iOS keeps for the hotspots of every regia known here
    /// (before their credentials go): it no longer rejoins them by itself.
    private func forgetHotspotNetworks() async {
        await forgetNetworks(knownHotspotSSIDs(), keepingCurrent: false)
    }

    /// The hotspot names of every regia known here.
    private func knownHotspotSSIDs() -> [String] {
        let ssids = HotspotCredentialStore(store: deps.secrets).all().map(\.ssid) + [regiaHotspot?.ssid].compactMap { $0 }
        return Array(Set(ssids)).sorted()
    }

    /// Removes these networks from iOS. `keepingCurrent`: not one the
    /// pairing of now uses, nor the one of a pairing in progress (a regia
    /// paired again on the same hotspot before its old unpairing was told:
    /// the told unpairing must not throw the phone off it).
    private func forgetNetworks(_ ssids: [String], keepingCurrent: Bool) async {
        let inUse = keepingCurrent ? Set(knownHotspotSSIDs() + [pairing.networkInUse].compactMap { $0 }) : []
        for ssid in Set(ssids).subtracting(inUse).sorted() { await deps.hotspot.forget(ssid: ssid) }
    }

    /// How long «Collegati alla rete» waits for iOS (its alert waits for a
    /// tap; with the Personal Team it may never answer).
    nonisolated static let hotspotAnswerWait: Duration = .seconds(30)

    /// The paired regia does not answer: join its hotspot again.
    public func joinRegiaHotspot() async {
        guard let network = regiaHotspot else { return }
        toast.show(String(localized: "Mi collego alla rete «\(network.ssid)»: se iOS chiede, conferma…"), .working)
        let hotspot = deps.hotspot
        let outcome = await withTaskGroup(of: HotspotJoinOutcome?.self) { group in
            group.addTask { await hotspot.join(network) }
            group.addTask {
                await PairingFlow.realSleep(Self.hotspotAnswerWait)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? .failed
        }
        switch outcome {
        case .joined:
            toast.show(String(localized: "Collegato alla rete «\(network.ssid)»: cerco la regia…"), .done)
            await refresh()
        case .failed:
            toast.show(
                String(localized: "iOS non si è collegato da solo: Impostazioni › Wi-Fi › «\(network.ssid)», poi torna qui."), .refused)
        }
    }

    /// One look at everything: the queue, the space, the regia.
    public func refresh() async {
        await reloadItems()
        await checkRegia()
        await measureStaging()
    }

    private func measureStaging() async {
        let staging = deps.staging
        stagingBytes = await Task.detached { staging.bytesUsed() }.value
    }

    private func startLoops(_ timing: LoopTiming) {
        loops.forEach { $0.cancel() }
        loops = [
            repeating(timing.reload) { await $0.reloadItems() },
            repeating(timing.run) { await $0.runPass() },
            repeating(timing.check) { model in
                await model.checkRegia()
                await model.measureStaging()
                await model.retryUnpairings(force: false)
            },
            repeating(timing.retry) { model in
                guard let runtime = model.runtime else { return }
                await runtime.engine.retryWaiting()
                // The safety net: an upload «in invio» nothing follows.
                await runtime.engine.followIdleSending()
            },
        ]
    }

    /// `body` every `interval` while active; one run at a time.
    private func repeating(
        _ interval: Duration, _ body: @escaping @MainActor (AppModel) async -> Void
    ) -> Task<Void, Never> {
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let model = self else { return }
                guard model.isActive else { continue }
                await body(model)
            }
        }
    }

    public func reloadItems() async {
        let all = (try? await deps.store.items()) ?? []
        items = all.filter { $0.state != .cancelled }.sorted { $0.createdAt > $1.createdAt }
        for item in all where item.state == .delivered && CameraRecordingID.isCamera(item.recordingID) {
            deps.camera.delivered(recordingID: item.recordingID)
        }
    }

    /// `GET /me`: the connection status; it is also what makes the phone
    /// appear on the regia as «chiede di partecipare».
    func checkRegia() async {
        endAutoSendIfOver()
        if recordUnreadable {
            await readRecordAgain()
        }
        if runtime == nil, runtimePending, let record {
            await openRuntime(record)
        }
        guard usesRegia else {
            connection = .off
            return
        }
        guard let runtime, let asked = record else {
            if record == nil, !recordUnreadable, connection != .pairingLost { connection = .notPaired }
            return
        }
        let askedBy = runtimeID
        let result: Result<MeOut, MobileAPIError>
        do {
            result = .success(try await runtime.regia.me())
        } catch {
            result = .failure(error)
        }
        // A pairing replaced while asking: its answer is old, it changes nothing.
        // Turned off while asking: the same.
        guard askedBy == runtimeID, record == asked, usesRegia else { return }
        if case .failure = result { regiaDidNotSay() }
        switch result {
        case .success(let me):
            unreachableInARow = 0
            deps.preferences.regiaReached = true
            if let event = me.event {
                deps.preferences.remember(eventID: event.eventID, name: event.name)
                eventNames = deps.preferences.eventNames
            }
            connection = ConnectionStatus(me: result)
            regiaSaid(eventID: me.event?.eventID)
            await flushPendingCancels(runtime, asked)
        case .failure(.api(let api)) where api.code == .deviceRevoked || api.code == .deviceUnknown:
            // PROTOCOL.md § 5: the regia removed or forgot this phone.
            await forgetRevokedPairing()
        // Another key at this address (another regia's hotspot on the same
        // IP, or ours regenerated): never destructive, the pairing stays; the
        // other saved addresses are tried as for silence.
        case .failure(.transport), .failure(.serverIdentityMismatch):
            connection = ConnectionStatus(me: result)
            unreachableInARow += 1
            if unreachableInARow >= Self.failoverAfter {
                unreachableInARow = 0
                await tryOtherAddresses(asked)
            }
        case .failure:
            connection = ConnectionStatus(me: result)
        }
    }

    /// The Keychain answered nothing at launch: read the pairing again.
    private func readRecordAgain() async {
        let saved: PairingRecord?
        do {
            saved = try records.loadChecked()
        } catch {
            return
        }
        recordUnreadable = false
        if deps.preferences.usesRegia == nil { usesRegia = saved != nil || !pendingUnpairings.isEmpty }
        guard record == nil else { return }
        record = saved
        if let saved {
            connection = .checking
            await openRuntime(saved)
        } else {
            await cleanOldQueue(using: offline)
            connection = usesRegia ? .notPaired : .off
        }
    }

    func openRuntime(_ record: PairingRecord) async {
        do {
            let runtime = try deps.makeRuntime(record)
            guard usesRegia else {
                // Closed at once, never started: the parts iOS still carries
                // for an app killed while it was being turned off stop here.
                await runtime.shutdown()
                runtimePending = false
                connection = .off
                await cleanOldQueue(using: offline)
                return
            }
            runtimeID = UUID()
            self.runtime = runtime
            runtimePending = false
            // Before `start`: it resumes and sends what is in the queue.
            await cleanOldQueue(using: runtime.engine)
            await runtime.engine.start()
        } catch is SecretStoreError {
            // The Keychain could not be read now (locked): built again later.
            runtime = nil
            runtimePending = true
            connection = .checking
        } catch {
            runtime = nil
            runtimePending = false
            await cleanOldQueue(using: offline)
            connection = .pairingLost
            toast.show(String(localized: "Il collegamento salvato non si può usare: inquadra di nuovo il QR della regia."), .refused)
        }
    }

    /// Ends the current runtime for good, BEFORE another one starts: its
    /// queue sends nothing more, its late answers are ignored, its session
    /// is closed (a token never crosses to another regia).
    func endRuntime() async {
        guard let old = runtime else { return }
        runtime = nil
        runtimeID = UUID()
        await old.shutdown()
    }

    /// The current address does not answer: the other saved addresses of the
    /// same regia (same pin) are asked at once; the one that answers goes
    /// first and the session moves there.
    private func tryOtherAddresses(_ asked: PairingRecord) async {
        guard let host = await deps.probeHosts(asked) else { return }
        guard record == asked, host != asked.hosts.first else { return }
        var moved = asked
        moved.hosts = [host] + asked.hosts.filter { $0 != host }
        do {
            try records.save(moved)
        } catch {
            return
        }
        await endRuntime()
        record = moved
        connection = .checking
        await openRuntime(moved)
    }

    // MARK: - Connessioni

    /// The regia wants a new QR (`PairingFlow.onScanAgain`).
    private func scanAgain(_ message: String) {
        guard !isCameraRecording else {
            scanAfterRecording = message
            toast.show(String(localized: "Il codice QR è scaduto: quando fermi la registrazione si apre lo scanner."), .refused)
            return
        }
        openScanner()
        scannerMessage = message
    }

    /// Refused while recording: the scanner needs the camera, and would end it.
    public func openScanner() {
        guard !isCameraRecording else {
            toast.show(Self.notWhileRecording, .refused)
            return
        }
        scanAfterRecording = nil
        // Asked again every time: the camera screen may still have the camera.
        cameraState = .checking
        scannerMessage = nil
        debouncer = ScanDebouncer()
        isScannerOpen = true
    }

    static let notWhileRecording = String(localized: "Mentre registri non si può: ferma la ripresa e riprova.")

    /// «Modalità serata». Refused while recording: it closes the camera.
    public func setEveningMode(_ on: Bool) {
        guard !on || !isCameraRecording else {
            toast.show(Self.notWhileRecording, .refused)
            return
        }
        isEveningMode = on
    }

    public func closeScanner() {
        isScannerOpen = false
        scannerMessage = nil
    }

    /// A QR the camera read. Only a CutManAI pairing QR closes the scanner
    /// and starts pairing; anything else says why and keeps scanning.
    public func scanned(_ payload: String) {
        guard debouncer.shouldHandle(payload, at: deps.now()) else { return }
        switch QRScan.evaluate(payload) {
        case .refused(let message):
            scannerMessage = message
        case .invite(let invite):
            isScannerOpen = false
            scannerMessage = nil
            sheet = .connections
            pairing.begin(invite)
        }
    }

    /// «Annulla» while pairing. Refused once the regia accepted (the pairing
    /// is being saved): no «annullato» for a pairing that went through.
    public func cancelPairing() {
        guard pairing.cancel() else { return }
        toast.show(String(localized: "Collegamento annullato."), .done)
    }

    /// The regia accepted: the record replaces the old one (kept until now,
    /// so «Inquadra un altro QR» never leaves the phone without a regia).
    /// Saved FIRST: if it cannot be saved, the old pairing stays as it was.
    private func paired(_ new: PairingRecord) async -> Bool {
        let old = record
        do {
            try records.save(new)
        } catch {
            toast.show(String(localized: "Il telefono non ha potuto salvare il collegamento: inquadra un QR nuovo."), .refused)
            return false
        }
        deps.preferences.regiaReached = true
        // A QR of the regia: it is wanted.
        usesRegia = true
        // The old queue and session end before the new ones start: nothing
        // is sent twice, and no token of one pairing reaches the other.
        await endRuntime()
        if let old, !old.isSameRegistration(as: new) {
            // Another regia, or another identity on it: its upload tokens and
            // its cancels still to send mean nothing here.
            let vault = UploadTokenVault(store: deps.secrets)
            for uploadID in vault.storedUploadIDs() { vault.remove(for: uploadID) }
            deps.preferences.pendingCancels = deps.preferences.pendingCancels.filter {
                $0.registration != old.sessionTokenKey
            }
        }
        deleteSessionTokens()
        record = new
        recordUnreadable = false
        connection = .checking
        unreachableInARow = 0
        await openRuntime(new)
        // Videos stopped because the pairing was lost go again by themselves.
        for item in items where item.state == .stopped
            && (item.stopReason == .pairingLost || item.stopReason == .serverIdentityChanged)
        {
            _ = try? await engine.retry(item.id)
        }
        toast.show(String(localized: "Collegato a \(new.regiaName)."), .done)
        await refresh()
        return true
    }

    /// Every session token slot (this pairing's, older ones, the legacy one).
    private func deleteSessionTokens() {
        let keys = (try? deps.secrets.keys(withPrefix: SessionClient.tokenStorageKey)) ?? []
        for key in keys { try? deps.secrets.delete(key) }
    }

    /// The secrets of a pairing, all of them. Returns what could not be
    /// deleted (said to the user, never hidden).
    private func wipePairing(_ old: PairingRecord?) -> [String] {
        var failed: [String] = []
        let vault = UploadTokenVault(store: deps.secrets)
        for uploadID in vault.storedUploadIDs() { vault.remove(for: uploadID) }
        deleteSessionTokens()
        let blob = try? DeviceKeyStore.storedBlob(in: deps.secrets)
        do {
            try DeviceKeyStore.delete(from: deps.secrets)
        } catch {
            // Never reused for a new pairing (§ 11.2): deleted before it, or
            // that pairing refused.
            // Not even readable: «some key, kept», refused all the same.
            deps.preferences.retiredDeviceKey = blob.map(RetiredDeviceKey.fingerprint) ?? RetiredDeviceKey.unknown
            failed.append(Self.keyLeft)
        }
        do {
            try records.delete()
        } catch {
            failed.append(Self.recordLeft)
        }
        HotspotCredentialStore(store: deps.secrets).deleteAll()
        regiaHotspot = nil
        if let old {
            deps.preferences.pendingCancels = deps.preferences.pendingCancels.filter {
                $0.registration != old.sessionTokenKey
            }
        }
        return failed
    }

    /// `/me` said `device_revoked` or `device_unknown` (PROTOCOL.md § 5): the
    /// regia removed this phone. Its pairing is forgotten; the videos stay
    /// in the list and go again after a new QR.
    private func forgetRevokedPairing() async {
        let old = record
        await endRuntime()
        await forgetHotspotNetworks()
        _ = wipePairing(old)
        record = nil
        connection = .pairingLost
        toast.show(String(localized: "La regia ha tolto questo telefono: inquadra un QR nuovo della regia per collegarlo di nuovo."), .refused)
    }

    /// Cancels the regia could not be told about when they were made: sent
    /// again once that regia answers (at most once a minute; the ones that
    /// still cannot be sent wait, up to two weeks).
    private func flushPendingCancels(_ runtime: PairedRuntime, _ asked: PairingRecord) async {
        let now = deps.now()
        let prefs = deps.preferences
        let fresh = prefs.pendingCancels.filter { now.timeIntervalSince($0.since) < AppPreferences.pendingCancelLifetime }
        if fresh.count != prefs.pendingCancels.count { prefs.pendingCancels = fresh }
        let mine = fresh.filter { $0.registration == asked.sessionTokenKey }
        guard !mine.isEmpty else { return }
        if let last = lastCancelFlush, now.timeIntervalSince(last) < Self.cancelFlushInterval { return }
        lastCancelFlush = now
        let askedBy = runtimeID
        for pending in mine {
            let done: Bool
            do {
                _ = try await runtime.regia.cancelUpload(uploadID: pending.uploadID)
                done = true
            } catch {
                switch error {
                case .api(let api):
                    // Delivered or ended there (409), or this phone revoked:
                    // nothing left to cancel. Not found (404): its evening is
                    // closed now; it may open again, so it waits.
                    done = api.code != .uploadNotFound
                default:
                    done = false
                }
            }
            guard askedBy == runtimeID else { return }
            if done { prefs.pendingCancels = prefs.pendingCancels.filter { $0 != pending } }
        }
    }

    // MARK: - Impostazioni

    /// «Scollega questo telefono» (after the confirmation), PROTOCOL.md § 11:
    ///
    /// 1. the phone forgets everything of the pairing AT ONCE, whatever the
    ///    regia says or whether it answers (queue stopped, record, tokens,
    ///    session, the videos not delivered): the screen never waits for
    ///    the network;
    /// 2. what the retry needs is kept apart (`PendingUnpair`: addresses,
    ///    pin, the old device id and the old key, Keychain only);
    /// 3. `DELETE /me` with the session still held; done on `200` or
    ///    `device_revoked`; otherwise kept and tried again later (launch,
    ///    foreground, Wi-Fi change, growing pauses).
    ///
    /// The regia, told, revokes the phone, cancels its open uploads and
    /// frees its label.
    public func unpair() async {
        isConfirmingUnpair = false
        guard let old = record, !isUnpairing else { return }
        isUnpairing = true
        toast.show(String(localized: "Scollego il telefono…"), .working)
        stopWatching()
        await reloadItems()
        let live = items.filter { !$0.state.isFinal }
        // 1. The old queue stops; its session stays in memory only, for
        //    `DELETE /me` below.
        //    (Regia not in use: this one call goes, the user asked for it.)
        let session = runtime?.regia
        if let old = runtime {
            runtime = nil
            runtimeID = UUID()
            await old.engine.shutdown()
            await old.regia.detachStore()
        }
        // 2. Kept apart for the retry, BEFORE the key is wiped. The
        //    networks iOS keeps for the hotspot stay until the regia is
        //    told (`DELETE /me` may travel on one of them).
        let hotspots = knownHotspotSSIDs()
        let pending = keepForUnpairing(old, hotspotSSIDs: hotspots)
        // 3. Everything else, local.
        var failed = wipePairing(old)
        var videosLeft = 0
        for item in live {
            // «Invio automatico» must not bring it back by itself: written
            // BEFORE the removal (a catch-up may run during the awaits).
            var dismissed = deps.preferences.dismissedRecordings
            dismissed.insert(item.recordingID)
            deps.preferences.dismissedRecordings = dismissed
            do {
                _ = try await offline.cancel(item.id)
                try await deps.store.remove(item.id)
                if CameraRecordingID.isCamera(item.recordingID) {
                    // To the gallery if possible; if not, the file stays.
                    _ = await deps.camera.secure(recordingID: item.recordingID)
                    deps.camera.removed(recordingID: item.recordingID, deletingVideo: false)
                }
            } catch {
                videosLeft += 1
            }
        }
        if videosLeft > 0 {
            failed.append(videosLeft == 1
                    ? String(localized: "1 video della lista")
                    : String(localized: "\(String(videosLeft)) video della lista"))
        }
        record = nil
        connection = usesRegia ? .notPaired : .off
        pairing.cancel()
        scanAfterRecording = nil
        // Recording: the operator stays where they are, the messages say it.
        if !isCameraRecording { sheet = .connections }
        await reloadItems()
        startWatching()
        isUnpairing = false
        guard failed.isEmpty else {
            toast.show(Self.wipeLeftMessage(failed, videosLeft: videosLeft), .refused)
            await tellRegia(pending, session: session, announce: false, hotspots: hotspots)
            return
        }
        toast.show(String(localized: "Telefono scollegato. Lo dico alla regia…"), .working)
        await tellRegia(pending, session: session, announce: true, hotspots: hotspots)
    }

    static let keyLeft = String(localized: "la chiave del telefono")
    static let recordLeft = String(localized: "il collegamento salvato")

    /// What «Scollega» says when something stayed on the phone, and what to
    /// do about each: the saved pairing comes back at the next launch (so
    /// «Scollega» is there again), the key is deleted before the next
    /// pairing (never reused), videos are taken off by hand.
    static func wipeLeftMessage(_ failed: [String], videosLeft: Int) -> String {
        var advice: [String] = []
        if failed.contains(recordLeft) {
            advice.append(String(localized: "Riavvia l'app: il collegamento ricompare, premi di nuovo «Scollega»."))
        } else if failed.contains(keyLeft) {
            advice.append(String(localized: "La chiave non verrà riusata: la cancello prima del prossimo collegamento."))
        }
        if videosLeft > 0 {
            advice.append(String(localized: "I video rimasti li togli dalla lista con «Togli»."))
        }
        return String(
            localized:
                "Scollegato, ma il telefono non ha potuto cancellare: \(failed.joined(separator: ", ")). \(advice.joined(separator: " "))")
    }

    /// The first `DELETE /me` of «Scollega», with the session it still holds
    /// (or, when the record could not be kept, one best-effort try).
    /// The hotspot's networks go from iOS after it: with the record, once
    /// the regia is told or given up (`attemptUnpairing`); without one, now.
    private func tellRegia(
        _ pending: PendingUnpair?, session: (any RegiaStatusSource)?, announce: Bool, hotspots: [String]
    ) async {
        var outcome: UnpairOutcome = .retryLater
        if let pending {
            outcome =
                await serialUnpairing { model in
                    await model.attemptUnpairing(pending, held: session, extra: [])
                } ?? .retryLater
        } else {
            if let session {
                do {
                    _ = try await session.unpair()
                    outcome = .done
                } catch {
                    outcome = UnpairOutcome(.failure(error))
                }
            }
            // No record: never tried again, so nothing to keep them for.
            await forgetNetworks(hotspots, keepingCurrent: true)
        }
        await session?.close()
        guard announce else { return }
        switch outcome {
        case .done:
            toast.show(String(localized: "Telefono scollegato, anche in regia: la sua etichetta è di nuovo libera."), .done)
        case .retryLater where pending != nil && !usesRegia:
            toast.show(String(localized: "Telefono scollegato. La regia non risponde: glielo dico quando riaccendi «Usa la regia»."), .done)
        case .retryLater where pending != nil:
            toast.show(String(localized: "Telefono scollegato. La regia non risponde: glielo dico appena torna raggiungibile."), .done)
        case .giveUp, .retryLater:
            toast.show(String(localized: "Telefono scollegato. In regia va tolto a mano: «Camere» › «Scollega»."), .done)
        }
    }

    /// Moves what the retry of `DELETE /me` needs into its own record
    /// (PROTOCOL.md § 11.2): the addresses, the pin, the device id and the
    /// device key's blob. `nil` when the key or the record could not be
    /// kept (then «Scollega» tries once, now, and never again).
    private func keepForUnpairing(_ old: PairingRecord, hotspotSSIDs: [String]) -> PendingUnpair? {
        guard let blob = try? DeviceKeyStore.storedBlob(in: deps.secrets) else { return nil }
        let pending = PendingUnpair(record: old, keyBlob: blob, since: deps.now(), hotspotSSIDs: hotspotSSIDs)
        do {
            try PendingUnpairStore(store: deps.secrets).save(pending)
        } catch {
            return nil
        }
        return pending
    }

    /// What set off an attempt to tell the regia.
    enum UnpairTrigger {
        /// «Scollega» itself, or the timer once the pause is over: counts
        /// toward the growing pause.
        case scheduled
        /// Launch, foreground, a Wi-Fi change seen by the app, a look of
        /// the hotspot's join loop set off by its timer: does not wait for
        /// the pause, at most once per `PendingUnpair.eventSpacing`, and
        /// does not lengthen the pause.
        case event
        /// A QR of that regia just scanned (§ 11.6), and the pairing's
        /// network changed since (iOS joined the hotspot, the user did):
        /// now, whatever came before.
        case user
    }

    /// One `DELETE /me` attempt, and its record updated: deleted (with its
    /// key) when done or given up, otherwise the next pause set.
    @discardableResult
    private func attemptUnpairing(
        _ pending: PendingUnpair, held: (any RegiaStatusSource)?, extra: [MobileEndpoint],
        trigger: UnpairTrigger = .scheduled
    ) async -> UnpairOutcome {
        let result: Result<Unpaired, MobileAPIError>
        if let held {
            do {
                result = .success(try await held.unpair())
            } catch {
                result = .failure(error)
            }
        } else {
            result = await deps.unpairAtRegia(pending, extra)
        }
        let outcome = UnpairOutcome(result)
        let store = PendingUnpairStore(store: deps.secrets)
        switch outcome {
        case .done, .giveUp:
            store.delete(pending)
            await forgetNetworks(pending.hotspotSSIDs ?? [], keepingCurrent: true)
        case .retryLater:
            let now = deps.now()
            var next = pending
            next.lastAttemptAt = now
            if trigger == .scheduled || next.attempts == 0 {
                next.attempts += 1
                next.nextAttemptAt = now.addingTimeInterval(PendingUnpair.pause(afterAttempt: next.attempts))
            } else {
                // Not a step of the pause: the timer's next try is not sooner.
                // (A time set before the clock went back does not count.)
                let kept =
                    pending.nextAttemptAt.timeIntervalSince(now) > PendingUnpair.pause(afterAttempt: .max)
                    ? now : pending.nextAttemptAt
                next.nextAttemptAt = max(kept, now.addingTimeInterval(PendingUnpair.pause(afterAttempt: next.attempts)))
            }
            try? store.save(next)
        }
        return outcome
    }

    /// The unpairings still to tell the regia (PROTOCOL.md § 11.5): each
    /// one whose pause is over (`force`: launch, foreground, Wi-Fi change:
    /// every one). Records older than `PendingUnpair.lifetime` go.
    func retryUnpairings(force: Bool) async {
        guard usesRegia else { return }
        _ = await serialUnpairing { model in
            await model.runPendingUnpairings(trigger: force ? .event : .scheduled, pin: nil, extra: [])
        }
    }

    /// PROTOCOL.md § 11.6: before `POST /pairing` with the QR of a regia
    /// this phone left without telling it, tell it first, so its old label
    /// is free and the phone comes back as itself, not as `CAM2`. The QR's
    /// addresses are tried first. One attempt: if the regia still cannot be
    /// told (it errs or is unreachable), pairing goes on, and the record is
    /// kept for later (the label may then be taken: the regia can rename).
    private func finishUnpairing(before invite: PairingInvite, trigger: UnpairTrigger) async {
        guard PendingUnpairStore(store: deps.secrets).all().contains(where: { $0.spkiPin == invite.spkiPin }) else {
            return
        }
        let endpoints = invite.endpoints
        let pin = invite.spkiPin
        _ = await serialUnpairing { model in
            await model.runPendingUnpairings(trigger: trigger, pin: pin, extra: endpoints)
        }
    }

    private func runPendingUnpairings(trigger: UnpairTrigger, pin: String?, extra: [MobileEndpoint]) async {
        let store = PendingUnpairStore(store: deps.secrets)
        let now = deps.now()
        for pending in store.all() {
            if let pin, pending.spkiPin != pin { continue }
            if now.timeIntervalSince(pending.since) > PendingUnpair.lifetime {
                store.delete(pending)
                await forgetNetworks(pending.hotspotSSIDs ?? [], keepingCurrent: true)
                continue
            }
            var pending = pending
            if let ssids = pending.hotspotSSIDs, !ssids.isEmpty,
                now.timeIntervalSince(pending.since) > PendingUnpair.hotspotKeptFor
            {
                // A day after «Scollega»: iOS no longer keeps the hotspot
                // for a retry that may never reach the regia over it.
                await forgetNetworks(ssids, keepingCurrent: true)
                pending.hotspotSSIDs = []
                try? store.save(pending)
            }
            // Times in the future (the clock was set back) count as due:
            // never a record that waits for ever.
            let due = now >= pending.nextAttemptAt
                || pending.nextAttemptAt.timeIntervalSince(now) > PendingUnpair.pause(afterAttempt: .max)
            switch trigger {
            case .scheduled:
                if !due { continue }
            case .event:
                if !due, let last = pending.lastAttemptAt, last <= now,
                    now.timeIntervalSince(last) < PendingUnpair.eventSpacing
                {
                    continue
                }
            case .user:
                break
            }
            await attemptUnpairing(pending, held: nil, extra: extra, trigger: trigger)
        }
    }

    /// Runs `work` after any unpairing run in progress: one at a time, so a
    /// record is never sent or rewritten twice at once.
    private func serialUnpairing<T: Sendable>(
        _ work: @escaping @MainActor @Sendable (AppModel) async -> T
    ) async -> T? {
        while let running = unpairRun {
            await running.value
            if unpairRun == running { unpairRun = nil }
        }
        let task = Task { @MainActor [weak self] () -> T? in
            guard let self else { return nil }
            return await work(self)
        }
        let marker = Task<Void, Never> { _ = await task.value }
        unpairRun = marker
        let value = await task.value
        if unpairRun == marker { unpairRun = nil }
        return value
    }

    /// The unpairings the regia has not confirmed yet (tests, diagnostics).
    public var pendingUnpairings: [PendingUnpair] {
        PendingUnpairStore(store: deps.secrets).all()
    }

    /// How many videos «Scollega» would cancel.
    public var liveItemCount: Int {
        items.filter { !$0.state.isFinal }.count
    }

    /// Something is on its way to the regia right now.
    public var isSending: Bool {
        guard usesRegia, !isSendingPausedForHeat, case .connected = connection else { return false }
        return items.contains { $0.state == .preparing || $0.state == .sending }
    }

    // MARK: - Video

    /// Before the picker opens: asks for the library once; refuses with the
    /// reason when there is no access.
    public func prepareToPick() async -> Bool {
        var access = deps.videos.access()
        if access == .notDetermined {
            access = await deps.videos.requestAccess()
        }
        switch access {
        case .full, .limited:
            if libraryNotice == .denied { libraryNotice = nil }
            return true
        case .denied, .notDetermined:
            libraryNotice = .denied
            toast.show(String(localized: "Serve l'accesso alla galleria: vedi la spiegazione qui sotto."), .refused)
            return false
        }
    }

    /// The videos picked by hand go into the queue.
    public func addPicked(_ identifiers: [String]) async {
        guard !identifiers.isEmpty else { return }
        var added = 0
        var already = 0
        var refused = 0
        var unreadable = 0
        /// Copies of a Log, with the regia's file of the same recording.
        var logs: [NewTransfer?] = []
        var picked: Set<String> = []
        for id in identifiers {
            if deps.videos.isOriginal(localIdentifier: id) {
                logs.append(deps.videos.transfer(forLocalIdentifier: id, automatic: false))
                continue
            }
            guard let new = deps.videos.transfer(forLocalIdentifier: id, automatic: false) else {
                unreadable += 1
                continue
            }
            var dismissed = deps.preferences.dismissedRecordings
            if dismissed.remove(new.recordingID) != nil { deps.preferences.dismissedRecordings = dismissed }
            picked.insert(new.recordingID)
            let known = items.contains { $0.recordingID == new.recordingID }
            do {
                let item = try await engine.enqueue(new)
                if known {
                    already += 1
                } else if item.state == .stopped {
                    refused += 1
                } else {
                    added += 1
                }
            } catch {
                unreadable += 1
            }
        }
        await reloadItems()
        var originals = 0
        var haveStandard = 0
        for log in logs {
            if let standard = log?.recordingID {
                guard items.contains(where: { $0.recordingID == standard }) else {
                    haveStandard += 1
                    continue
                }
                // Picked together, the Standard says it.
                if !picked.contains(standard) { already += 1 }
            } else {
                originals += 1
            }
        }
        // With limited access the picker lists every video, but the app can
        // read only those the videomaker allowed: say so, not «unreadable».
        let outsideSelection = unreadable > 0 && deps.videos.access() == .limited
        if outsideSelection {
            libraryNotice = .outsideSelection
        } else if libraryNotice == .outsideSelection {
            libraryNotice = nil
        }
        toast.show(
            Self.pickSummary(
                added: added, already: already, refused: refused, unreadable: unreadable, originals: originals,
                haveStandard: haveStandard,
                waitsFor: !usesRegia ? .regiaOn : record == nil ? .pairing : nil,
                outsideSelection: outsideSelection),
            added > 0 || already > 0 ? .done : .refused)
    }

    /// What the videos just picked wait for.
    enum PickWait {
        case regiaOn, pairing
    }

    /// The toast after picking: `2 video in coda · 1 non si può leggere`.
    static func pickSummary(
        added: Int, already: Int, refused: Int, unreadable: Int, originals: Int = 0, haveStandard: Int = 0,
        waitsFor: PickWait?, outsideSelection: Bool = false
    ) -> String {
        var parts: [String] = []
        if added > 0 {
            let queued =
                switch waitsFor {
                case nil: added == 1
                    ? String(localized: "1 video in coda") : String(localized: "\(String(added)) video in coda")
                case .regiaOn:
                    added == 1
                        ? String(localized: "1 video in coda: parte quando accendi «Usa la regia»")
                        : String(localized: "\(String(added)) video in coda: partono quando accendi «Usa la regia»")
                case .pairing:
                    added == 1
                        ? String(localized: "1 video in coda: parte dopo il collegamento")
                        : String(localized: "\(String(added)) video in coda: partono dopo il collegamento")
                }
            parts.append(queued)
        }
        if already > 0 { parts.append(already == 1
                ? String(localized: "1 era già in lista")
                : String(localized: "\(String(already)) erano già in lista")) }
        if refused > 0 {
            parts.append(refused == 1
                    ? String(localized: "1 non accettato: vedi Invii")
                    : String(localized: "\(String(refused)) non accettati: vedi Invii"))
        }
        if originals > 0 {
            parts.append(originals == 1
                    ? String(localized: "1 non è uno Standard: non va in regia")
                    : String(localized: "\(String(originals)) non sono Standard: non vanno in regia"))
        }
        if haveStandard > 0 {
            parts.append(
                haveStandard == 1
                    ? String(localized: "1 non è uno Standard: scegli il suo video Standard")
                    : String(localized: "\(String(haveStandard)) non sono Standard: scegli i loro video Standard"))
        }
        if unreadable > 0 && outsideSelection {
            parts.append(
                unreadable == 1
                    ? String(localized: "1 non è tra i video consentiti all'app: vedi Invii")
                    : String(localized: "\(String(unreadable)) non sono tra i video consentiti all'app: vedi Invii"))
        } else if unreadable > 0 {
            parts.append(unreadable == 1
                    ? String(localized: "1 non si può leggere")
                    : String(localized: "\(String(unreadable)) non si possono leggere"))
        }
        return parts.isEmpty ? String(localized: "Nessun video aggiunto.") : parts.joined(separator: " · ")
    }

    // MARK: - Invii

    /// «Togli» (the ✕ or the button): a video with an upload open on the
    /// regia asks first; any other goes at once.
    public func requestRemove(_ id: UUID) async {
        guard let item = items.first(where: { $0.id == id }), !busy.contains(id) else { return }
        // The regia has a delivered one: nothing can be lost.
        if item.state != .delivered, CameraRecordingID.isCamera(item.recordingID) {
            busy.insert(id)
            let safe = await deps.camera.secure(recordingID: item.recordingID)
            busy.remove(id)
            if !safe {
                pendingRemoval = RemovalQuestion(
                    id: id, text: String(localized: "Questo video è solo qui: non è in galleria né in regia. Eliminarlo per sempre?"),
                    deletesVideo: true)
                return
            }
        }
        if item.uploadID != nil && !item.state.isFinal {
            pendingRemoval = RemovalQuestion(
                id: id, text: String(localized: "Il video è a metà invio (\(ScreenFormat.percent(item.progress))). Toglierlo?"))
            return
        }
        await perform(.remove, on: id)
    }

    /// «Togli» confirmed in the question (the id is the question's: the
    /// dialog may already have cleared `pendingRemoval` when this runs).
    /// `deletesVideo`: the question's, for the same reason.
    public func confirmRemoval(_ id: UUID, deletesVideo: Bool = false) async {
        if pendingRemoval?.id == id { pendingRemoval = nil }
        await perform(.remove, on: id, deletesVideo: deletesVideo)
    }

    public func perform(_ action: TransferAction, on id: UUID, deletesVideo: Bool = false) async {
        guard !busy.contains(id), let item = items.first(where: { $0.id == id }) else { return }
        busy.insert(id)
        defer { busy.remove(id) }
        switch action {
        case .retry, .resendHere:
            guard usesRegia else {
                toast.show(Self.regiaIsOff, .refused)
                return
            }
            guard runtime != nil else {
                toast.show(String(localized: "Collega prima il telefono alla regia, in Connessioni."), .refused)
                return
            }
            toast.show(action == .retry
                    ? String(localized: "Riprovo…") : String(localized: "Lo mando nella serata aperta…"), .working)
            do {
                let next: TransferItem
                if action == .retry {
                    next = try await engine.retry(id)
                } else {
                    next = try await engine.resendHere(id)
                }
                if next.state == .stopped {
                    toast.show(TransferPresenter.row(next, eventNames: eventNames).statusText, .refused)
                } else {
                    toast.show(
                        action == .retry
                            ? String(localized: "Di nuovo in invio: \(item.originalName)")
                            : String(localized: "Mandato nella serata aperta: \(item.originalName)"),
                        .done)
                }
            } catch {
                toast.show(String(localized: "Non riuscito: riprova tra poco."), .refused)
            }
        case .remove:
            toast.show(String(localized: "Tolgo…"), .working)
            // FIRST: «Invio automatico» must never bring it back, even if the
            // removal below fails half-way or a catch-up runs during it.
            var dismissed = deps.preferences.dismissedRecordings
            dismissed.insert(item.recordingID)
            deps.preferences.dismissedRecordings = dismissed
            do {
                var regia: RegiaCancel = .nothingOpen
                if !item.state.isFinal {
                    regia = try await engine.cancel(id).regia
                }
                if case .notReached(let uploadID) = regia { tellLater(uploadID) }
                try await deps.store.remove(id)
                if CameraRecordingID.isCamera(item.recordingID) {
                    deps.camera.removed(recordingID: item.recordingID, deletingVideo: deletesVideo)
                }
                if deletesVideo {
                    toast.show(String(localized: "Video eliminato."), .done)
                    break
                }
                switch regia {
                case .alreadyDelivered:
                    toast.show(String(localized: "Era già arrivato in regia: tolto solo dalla lista."), .done)
                case .notReached where record != nil && !usesRegia:
                    toast.show(String(localized: "Tolto dalla lista. Lo dico alla regia quando riaccendi «Usa la regia»."), .done)
                case .notReached where record != nil:
                    toast.show(
                        String(localized: "Tolto dalla lista. La regia non risponde: glielo dico appena torna raggiungibile."), .done)
                case .cancelled, .nothingOpen, .notReached:
                    toast.show(String(localized: "Tolto dalla lista: il video resta in galleria."), .done)
                }
            } catch {
                toast.show(String(localized: "Non si è potuto togliere: riprova."), .refused)
            }
        }
        await reloadItems()
    }

    // MARK: - Derived

    public var rows: [TransferRow] {
        items.map { TransferPresenter.row($0, eventNames: eventNames, isHeld: !usesRegia) }
    }

    public var eveningLine: (text: String, progress: Double?) {
        TransferPresenter.eveningLine(items, isHeld: !usesRegia)
    }

    /// The label for «Modalità serata».
    public var label: String? { connection.label }
}
