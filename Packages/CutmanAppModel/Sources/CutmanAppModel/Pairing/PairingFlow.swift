import CutmanProtocol
import Foundation
import Observation

/// Where a pairing is (N4, third phone, and its outcomes).
public enum PairingPhase: Sendable, Hashable {
    /// Nothing going on.
    case idle
    /// Looking for the regia at the QR's addresses and sending the request.
    case connecting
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
        case .connecting, .waiting: true
        default: false
        }
    }

    /// The outcome's title and sentence, for the end states.
    public var outcome: (title: String, message: String, role: ColorRole)? {
        switch self {
        case .accepted(let name, let label):
            let place = label.map { "Nella serata sei \($0)." } ?? "In regia ti aggiungeranno alla serata."
            return ("Collegato", "Questo telefono è collegato a \(name). \(place)", .delivered)
        case .rejected:
            return ("Rifiutato", "In regia hanno rifiutato questo telefono. Se è un errore, inquadra un QR nuovo.", .stopped)
        case .expired:
            return ("Tempo scaduto", "In regia non hanno premuto «Accetta» in tempo (2 minuti). Inquadra un QR nuovo.", .stopped)
        case .failed(let message):
            return ("Collegamento non riuscito", message, .stopped)
        case .idle, .connecting, .waiting:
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

    /// How long a request lives on the regia (PROTOCOL.md § 4: 2 minutes).
    nonisolated public static let requestLifetime: TimeInterval = 120

    @ObservationIgnored private let service: any PairingService
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let uptime: @Sendable () -> TimeInterval
    @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private let grace: TimeInterval
    @ObservationIgnored private let pendingCap: TimeInterval
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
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

    public init(
        service: any PairingService,
        phase: PairingPhase = .idle,
        pollInterval: Duration = .milliseconds(1500),
        grace: TimeInterval = 15,
        pendingCap: TimeInterval = 300,
        now: @escaping @Sendable () -> Date = Date.init,
        uptime: @escaping @Sendable () -> TimeInterval = PairingFlow.monotonicSeconds,
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.service = service
        self.phase = phase
        self.pollInterval = pollInterval
        self.grace = grace
        self.pendingCap = pendingCap
        self.now = now
        self.uptime = uptime
        self.sleep = sleep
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
        phase = .connecting
        let beforeRequest = beforeRequest
        task = Task { [weak self] in
            // Awaited here, not inside `run`: an extra await at the top of
            // `run` crashed the Swift 6.2 task allocator ("freed pointer was
            // not the last allocation") at its later `sleep`.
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
        return wasActive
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

    private func run(_ invite: PairingInvite, generation mine: Int) async {
        guard isCurrent(mine) else { return }
        let sent: PairingRequestSent
        do {
            sent = try await service.start(invite)
        } catch {
            let failure = error as? PairingFailure ?? .other("Collegamento non riuscito: riprova con un QR nuovo.")
            guard isCurrent(mine) else { return }
            if failure == .unreachable && isFirstContact() {
                phase = .failed(PairingFailure.localNetworkMessage)
            } else {
                phase = .failed(failure.message)
            }
            return
        }
        guard isCurrent(mine) else { return }
        onRegiaReached?()
        // The deadline on the phone's own clock, from the answer; the
        // server's `expires_at` is on the PC's clock and is not compared.
        let deadline = uptime() + Self.requestLifetime
        phase = .waiting(matchCode: sent.started.matchCode, expiresAt: now().addingTimeInterval(Self.requestLifetime))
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
                case .serverIdentityMismatch:
                    phase = .failed(PairingFailure.identityMismatch.message)
                    return
                default:
                    // The Wi-Fi hiccupped: poll again, until well past the end.
                    if uptime() > deadline + grace {
                        phase = .expired
                        return
                    }
                    continue
                }
            }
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
                    phase = .failed("La regia ha accettato senza dare un'identità al telefono: aggiorna la regia.")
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
                    phase = .accepted(regiaName: invite.name, label: status.label)
                } else {
                    phase = .failed(
                        "In regia hanno accettato, ma il telefono non ha potuto salvare il collegamento. Inquadra un QR nuovo.")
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
