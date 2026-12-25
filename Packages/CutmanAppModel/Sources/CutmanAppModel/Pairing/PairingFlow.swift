import CutmanProtocol
import Foundation
import Observation

/// Where a pairing is (N4, third phone, and its outcomes).
public enum PairingPhase: Sendable, Hashable {
    /// Nothing going on.
    case idle
    /// Looking for the regia at the QR's addresses and sending the request.
    case connecting
    /// No address answered (PROTOCOL.md § 3, contract v1.2): the user joins
    /// the regia's hotspot `ssid` in Settings › Wi-Fi while iOS is asked to
    /// join it too; the phone keeps looking for the regia meanwhile.
    case joinNetworkByHand(ssid: String)
    /// The regia has the request: both screens show `matchCode`; the
    /// operator presses «Accetta» before `expiresAt` (2 minutes).
    case waiting(matchCode: String, expiresAt: Date)
    /// Paired. `label` is the evening's label when «Accetta» gave one.
    case accepted(regiaName: String, label: String?)
    case rejected
    case expired
    /// Could not start, or broke off: the sentence says why.
    case failed(String)

    /// Still in progress (the screen offers «Annulla»).
    public var isActive: Bool {
        switch self {
        case .connecting, .waiting, .joinNetworkByHand: true
        default: false
        }
    }

    /// The outcome's title and sentence, for the end states.
    public var outcome: (title: String, message: String, role: ColorRole)? {
        switch self {
        case .accepted(let name, let label):
            let message =
                if let label {
                    String(localized: "Questo telefono è collegato a \(name). Nella serata sei \(label).")
                } else {
                    String(localized: "Questo telefono è collegato a \(name). In regia ti aggiungeranno alla serata.")
                }
            return (String(localized: "Collegato"), message, .delivered)
        case .rejected:
            return (String(localized: "Rifiutato"), String(localized: "In regia hanno rifiutato questo telefono. Se è un errore, inquadra un QR nuovo."), .stopped)
        case .expired:
            return (String(localized: "Tempo scaduto"), String(localized: "In regia non hanno premuto «Accetta» in tempo (2 minuti). Inquadra un QR nuovo."), .stopped)
        case .failed(let message):
            return (String(localized: "Collegamento non riuscito"), message, .stopped)
        case .idle, .connecting, .waiting, .joinNetworkByHand:
            return nil
        }
    }
}

/// The pairing, step by step: request (once), then poll `GET /pairing/{id}`
/// every `pollInterval` until the regia decides.
///
/// Time runs on the phone's own monotonic clock from the moment the regia
/// answered: the request lives `requestLifetime` there (PROTOCOL.md § 4), so
/// a phone clock minutes off the PC's never ends the wait early or late. Only
/// the regia's `expired` (or the request gone, `404`) ends it; a network
/// hiccup just waits for the next poll, until `grace` after the deadline.
/// A regia still saying `pending` well past it (`pendingCap`) is given up.
@MainActor
@Observable
public final class PairingFlow {
    public private(set) var phase: PairingPhase
    /// The regia accepted and the phone is saving the pairing: «Annulla»
    /// can no longer undo it.
    public private(set) var isFinishing = false
    /// A second line under the match code while the regia's address keeps
    /// answering with another key (`otherKeyNoteAfter` in a row).
    public private(set) var waitingNote: String?

    /// How long a request lives on the regia (PROTOCOL.md § 4: 2 minutes).
    nonisolated public static let requestLifetime: TimeInterval = 120
    /// After a `403 pairing_closed` / `pairing_invalid` once the phone went
    /// to the regia's hotspot: its code expired meanwhile (§ 3).
    nonisolated public static let rescanOnNetworkMessage = String(localized: "Ora sei sulla rete della regia: inquadra di nuovo il QR.")
    nonisolated public static let otherKeyNote = String(localized: "All'indirizzo risponde un altro computer: aspetto la regia giusta…")
    /// Answers with another key in a row before `otherKeyNote` shows.
    nonisolated static let otherKeyNoteAfter = 3

    @ObservationIgnored private let service: any PairingService
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let uptime: @Sendable () -> TimeInterval
    @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private let grace: TimeInterval
    @ObservationIgnored private let pendingCap: TimeInterval
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let hotspot: any HotspotJoining
    /// Looking for the regia again while the user joins by hand: at most
    /// this long apart (a Wi-Fi change or the app back in front: at once).
    @ObservationIgnored private let lookAgainEvery: Duration
    /// After iOS joined the hotspot: a few quick looks while the phone
    /// gets its address.
    @ObservationIgnored private let looksAfterJoin: Int
    /// The user may take a while in Settings; past this the attempt ends.
    @ObservationIgnored private let byHandLimit: TimeInterval
    @ObservationIgnored private let wakeup = Wakeup()
    /// The invite being paired (for «Copia password»), nil otherwise.
    @ObservationIgnored private var current: PairingInvite?
    /// Called with the hotspot of an accepted QR (nil: the QR had none), to
    /// keep it for the regia of `pin`.
    @ObservationIgnored public var onNetworkKnown: (@MainActor (HotspotNetwork?, _ pin: String) -> Void)?
    /// Called after a `403` on the regia's network (§ 3): scan again.
    @ObservationIgnored public var onScanAgain: (@MainActor (_ message: String) -> Void)?
    /// Called once with the record of an accepted pairing (it is saved and
    /// the session built there). `false`: it could not be saved.
    @ObservationIgnored public var onAccepted: (@MainActor (PairingRecord) async -> Bool)?
    /// Called when a regia answered the request (the network works).
    @ObservationIgnored public var onRegiaReached: (@MainActor () -> Void)?
    /// `true` while this phone has never reached a regia: «no answer» then
    /// means the «Rete locale» permission first.
    @ObservationIgnored public var isFirstContact: @MainActor () -> Bool = { false }
    /// Runs before the request is sent (PROTOCOL.md § 11.6: an unpairing
    /// of the same regia still to tell it goes first). Never sends
    /// `POST /pairing` itself.
    @ObservationIgnored public var beforeRequest: (@Sendable (PairingInvite) async -> Void)?
    /// Runs before a look of the hotspot's join loop that its timer set
    /// off (nothing says the network changed). Default: `beforeRequest`.
    @ObservationIgnored public var beforeRequestAgain: (@Sendable (PairingInvite) async -> Void)?

    public init(
        service: any PairingService,
        phase: PairingPhase = .idle,
        pollInterval: Duration = .milliseconds(1500),
        grace: TimeInterval = 15,
        pendingCap: TimeInterval = 300,
        hotspot: any HotspotJoining = ManualHotspotJoining(),
        lookAgainEvery: Duration = .seconds(3),
        looksAfterJoin: Int = 5,
        byHandLimit: TimeInterval = 600,
        now: @escaping @Sendable () -> Date = Date.init,
        uptime: @escaping @Sendable () -> TimeInterval = PairingFlow.monotonicSeconds,
        sleep: @escaping @Sendable (Duration) async -> Void = PairingFlow.realSleep
    ) {
        self.service = service
        self.phase = phase
        self.pollInterval = pollInterval
        self.grace = grace
        self.pendingCap = pendingCap
        self.now = now
        self.uptime = uptime
        self.sleep = sleep
        self.hotspot = hotspot
        self.lookAgainEvery = lookAgainEvery
        self.looksAfterJoin = looksAfterJoin
        self.byHandLimit = byHandLimit
    }

    /// The real wait, on `ContinuousClock` (it counts while the phone
    /// sleeps), the clock of the deadlines (`monotonicSeconds`). A static
    /// closure, not a closure literal as the default argument: that one,
    /// awaited in `run` after a nested await, aborted the Swift 6.2 task
    /// allocator ("freed pointer was not the last allocation").
    nonisolated public static let realSleep: @Sendable (Duration) async -> Void = { duration in
        guard duration > .zero else { return }
        try? await Task.sleep(for: duration, tolerance: nil, clock: ContinuousClock())
    }

    nonisolated private static let origin = ContinuousClock.now

    /// Seconds on `ContinuousClock` (it keeps counting while the phone sleeps;
    /// the wall clock may be wrong or change).
    nonisolated public static let monotonicSeconds: @Sendable () -> TimeInterval = {
        let elapsed = origin.duration(to: .now).components
        return TimeInterval(elapsed.seconds) + TimeInterval(elapsed.attoseconds) / 1e18
    }

    /// Starts pairing with a scanned invite (any earlier attempt is dropped).
    public func begin(_ invite: PairingInvite) {
        task?.cancel()
        generation += 1
        let mine = generation
        isFinishing = false
        waitingNote = nil
        phase = .connecting
        current = invite
        let beforeRequest = beforeRequest
        task = Task { [weak self] in
            // Before the request (PROTOCOL.md § 11.6). Here rather than in
            // `run`: while chasing a Swift 6.2 task-allocator abort ("freed
            // pointer was not the last allocation", cause not identified;
            // the default `sleep` closure was involved) this shape passed.
            if let beforeRequest { await beforeRequest(invite) }
            await self?.run(invite, generation: mine)
        }
    }

    /// «Annulla»: stops waiting. The request stays on the regia until it
    /// expires; the operator sees it disappear in 2 minutes. Refused (`false`)
    /// once the regia accepted and the pairing is being saved, or when
    /// nothing is in progress.
    @discardableResult
    public func cancel() -> Bool {
        guard !isFinishing else { return false }
        let wasActive = phase.isActive
        task?.cancel()
        task = nil
        generation += 1
        phase = .idle
        current = nil
        waitingNote = nil
        return wasActive
    }

    /// The Wi-Fi changed or the app came back in front: while the user joins
    /// the hotspot by hand, look for the regia now.
    public func networkMayHaveChanged() {
        wakeup.wake()
    }

    /// The hotspot of the attempt in progress (its QR's `wifi_ssid`): the
    /// phone may be on it, so iOS must not forget it meanwhile.
    public var networkInUse: String? {
        guard phase.isActive || isFinishing else { return nil }
        return current?.network?.ssid
    }

    /// The hotspot's password, only while the user is asked to join by hand
    /// (the screen's «Mostra»).
    public var passwordToJoinByHand: Secret? {
        guard case .joinNetworkByHand = phase else { return nil }
        return current?.network?.passphrase
    }

    /// Back to idle after an outcome was shown.
    public func dismiss() {
        guard !phase.isActive else { return }
        phase = .idle
    }

    /// Waits for the running attempt to end (tests).
    public func settle() async {
        await task?.value
    }

    private func isCurrent(_ mine: Int) -> Bool {
        mine == generation && !Task.isCancelled
    }

    /// `POST /pairing`, sent once (by `service.start`), and the hotspot of
    /// the QR joined first if no address answers (PROTOCOL.md § 3). nil:
    /// the attempt ended (the phase says how) or was dropped.
    private func request(_ invite: PairingInvite, generation mine: Int) async -> PairingRequestSent? {
        var viaHotspot = false
        var quickLooks = 0
        var byHandSince: TimeInterval?
        // iOS's own join, asked once, behind the by-hand screen: it may never
        // answer (Personal Team) or wait for the user's tap on its alert, so
        // it has no timeout of its own; it lives as long as this attempt.
        var joining: Task<Void, Never>?
        let join = JoinState()
        defer { joining?.cancel() }
        while true {
            let failure: PairingFailure
            switch await service.start(invite) {
            case .success(let sent): return sent
            case .failure(let error): failure = error
            }
            guard isCurrent(mine) else { return nil }
            // No address answered as the QR's regia and nothing was sent
            // (silence, another key, another server: every Windows hotspot
            // is 192.168.137.1, so a phone still on ANOTHER PC's hotspot
            // reaches the wrong server there): the QR names the regia's
            // hotspot, so join it and look again (§ 3).
            if Self.noneAnswered(failure), let network = invite.network {
                viaHotspot = true
                if joining == nil {
                    let hotspot = hotspot
                    let wakeup = wakeup
                    joining = Task {
                        guard await hotspot.join(network) == .joined, !Task.isCancelled else { return }
                        join.joined = true
                        wakeup.wake()
                    }
                }
                if join.joined {
                    // iOS joined it: a few quick looks while the phone gets
                    // its address.
                    join.joined = false
                    quickLooks = looksAfterJoin
                    phase = .connecting
                    await onTheRegiaNetwork(invite, changed: true)
                    guard isCurrent(mine) else { return nil }
                    continue
                }
                if quickLooks > 0 {
                    quickLooks -= 1
                    await sleep(.seconds(1))
                    guard isCurrent(mine) else { return nil }
                    continue
                }
                let started = byHandSince ?? uptime()
                byHandSince = started
                guard uptime() - started < byHandLimit else {
                    phase = .failed(failure.message)
                    return nil
                }
                // At once: the user can join in Settings while iOS is asked.
                phase = .joinNetworkByHand(ssid: network.ssid)
                let woken = await wakeup.wait(upTo: lookAgainEvery, sleep: sleep)
                guard isCurrent(mine) else { return nil }
                await onTheRegiaNetwork(invite, changed: woken)
                guard isCurrent(mine) else { return nil }
                continue
            }
            if viaHotspot && (failure == .codeInvalid || failure == .windowClosed) {
                // The code expired while joining; the regia draws a new QR.
                phase = .idle
                current = nil
                onScanAgain?(Self.rescanOnNetworkMessage)
                return nil
            }
            if (failure == .unreachable || failure == .noAnswer) && isFirstContact() {
                phase = .failed(PairingFailure.localNetworkMessage)
            } else {
                phase = .failed(failure.message)
            }
            return nil
        }
    }

    /// Whether iOS's join (a task of its own) has joined the network.
    @MainActor
    private final class JoinState {
        var joined = false
    }

    /// The probe found no address that is the QR's regia, and nothing was
    /// sent: no answer, another key (a pin mismatch, a TLS failure), or a
    /// server that is not a regia. With the QR's hotspot: join it.
    static func noneAnswered(_ failure: PairingFailure) -> Bool {
        switch failure {
        case .noAnswer, .identityMismatch, .notARegia: true
        default: false
        }
    }

    /// Maybe on the regia's network now: what must reach the regia before
    /// the request (an unpairing still to tell it, § 11.6) gets another try,
    /// so the phone never pairs again without it once the regia is reachable.
    /// `changed`: the network changed (iOS joined, a Wi-Fi change, the app
    /// back in front): `beforeRequest`, as for a new scan; a look of the
    /// timer: `beforeRequestAgain` (the app spaces those out).
    private func onTheRegiaNetwork(_ invite: PairingInvite, changed: Bool) async {
        guard let hook = changed ? beforeRequest : (beforeRequestAgain ?? beforeRequest) else { return }
        await hook(invite)
    }

    private func run(_ invite: PairingInvite, generation mine: Int) async {
        guard isCurrent(mine) else { return }
        guard let sent = await request(invite, generation: mine) else { return }
        guard isCurrent(mine) else { return }
        onRegiaReached?()
        // The deadline on the phone's own clock, from the answer; the
        // server's `expires_at` is on the PC's clock and is not compared.
        let deadline = uptime() + Self.requestLifetime
        phase = .waiting(matchCode: sent.started.matchCode, expiresAt: now().addingTimeInterval(Self.requestLifetime))
        // Another key at the regia's address (§ 1, § 3): that address does
        // not answer for now (the phone may be on ANOTHER PC's hotspot
        // meanwhile), polled again like any hiccup. Said on a second line
        // after a few in a row, and as the outcome if, when the time is up,
        // most failures since the last answer were that.
        var otherKeys = 0
        var otherErrors = 0
        var otherKeysInARow = 0
        while isCurrent(mine) {
            await sleep(pollInterval)
            guard isCurrent(mine) else { return }
            let status: PairingStatusOut
            do {
                status = try await service.status(of: sent, pin: invite.spkiPin)
            } catch {
                guard isCurrent(mine) else { return }
                switch error as? MobileAPIError ?? .transport(.unknown) {
                case .api(let api) where api.code == .pairingNotFound:
                    phase = .expired
                    return
                case let other:
                    // The Wi-Fi hiccupped: poll again, until well past the end.
                    if other == .serverIdentityMismatch {
                        otherKeys += 1
                        otherKeysInARow += 1
                        if otherKeysInARow >= Self.otherKeyNoteAfter { waitingNote = Self.otherKeyNote }
                    } else {
                        otherErrors += 1
                        otherKeysInARow = 0
                    }
                    if uptime() > deadline + grace {
                        phase = otherKeys > otherErrors ? .failed(PairingFailure.identityMismatch.message) : .expired
                        return
                    }
                    continue
                }
            }
            otherKeys = 0
            otherErrors = 0
            otherKeysInARow = 0
            waitingNote = nil
            guard isCurrent(mine) else { return }
            switch status.status {
            case .pending:
                // The regia decides when its request ends; a regia that never
                // says so is given up long after.
                if uptime() > deadline + grace + pendingCap {
                    phase = .expired
                    return
                }
            case .accepted:
                guard let deviceID = status.deviceID, !deviceID.isEmpty else {
                    phase = .failed(String(localized: "La regia ha accettato senza dare un'identità al telefono: aggiorna la regia."))
                    return
                }
                let others = invite.hosts.filter { $0 != sent.endpoint.host }
                let record = PairingRecord(
                    deviceID: deviceID, hosts: [sent.endpoint.host] + others, port: sent.endpoint.port,
                    spkiPin: invite.spkiPin, regiaName: invite.name, pairedAt: now())
                isFinishing = true
                let saved = await onAccepted?(record) ?? true
                isFinishing = false
                guard mine == generation else { return }
                if saved {
                    onNetworkKnown?(invite.network, invite.spkiPin)
                    phase = .accepted(regiaName: invite.name, label: status.label)
                } else {
                    phase = .failed(
                        String(localized: "In regia hanno accettato, ma il telefono non ha potuto salvare il collegamento. Inquadra un QR nuovo."))
                }
                return
            case .rejected:
                phase = .rejected
                return
            case .expired:
                phase = .expired
                return
            }
        }
    }
}
