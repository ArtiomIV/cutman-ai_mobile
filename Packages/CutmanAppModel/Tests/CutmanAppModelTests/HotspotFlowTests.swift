import CutmanProtocol
import CutmanTransfer
import Foundation
import Testing

@testable import CutmanAppModel

/// `start` answers in order (the last one repeats). A `.noAnswer` sent
/// nothing; every other answer counts as one `POST /pairing`.
actor SequencedPairing: PairingService {
    private var answers: [Result<PairingRequestSent, PairingFailure>]
    private let statusAnswer: PairingStatusOut
    private(set) var starts = 0
    private(set) var posts = 0

    init(_ answers: [Result<PairingRequestSent, PairingFailure>], status: PairingStatusOut) {
        self.answers = answers
        statusAnswer = status
    }

    func set(_ answers: [Result<PairingRequestSent, PairingFailure>]) { self.answers = answers }

    func start(_ invite: PairingInvite) async -> Result<PairingRequestSent, PairingFailure> {
        starts += 1
        let answer = answers.count > 1 ? answers.removeFirst() : answers[0]
        if answer != .failure(.noAnswer) { posts += 1 }
        return answer
    }

    func status(of request: PairingRequestSent, pin: String) async throws -> PairingStatusOut { statusAnswer }
}

/// iOS's answer to «join this network», scripted.
final class FakeHotspot: HotspotJoining, @unchecked Sendable {
    // @unchecked: every field is touched only under `lock`.
    private let lock = NSLock()
    private let outcome: HotspotJoinOutcome
    private var asked: [HotspotNetwork] = []
    private let onJoin: (@MainActor @Sendable () -> Void)?
    private let onForget: (@Sendable (String) -> Void)?
    /// iOS never answers (the Personal Team): the join ends only when cancelled.
    private let hangs: Bool
    private var cancelledJoins = 0
    var cancelled: Int { lock.withLock { cancelledJoins } }

    init(
        _ outcome: HotspotJoinOutcome, hangs: Bool = false, onJoin: (@MainActor @Sendable () -> Void)? = nil,
        onForget: (@Sendable (String) -> Void)? = nil
    ) {
        self.outcome = outcome
        self.hangs = hangs
        self.onJoin = onJoin
        self.onForget = onForget
    }

    private var forgot: [String] = []
    var joins: [HotspotNetwork] { lock.withLock { asked } }
    var forgotten: [String] { lock.withLock { forgot } }

    func forget(ssid: String) async {
        lock.withLock { forgot.append(ssid) }
        onForget?(ssid)
    }

    func join(_ network: HotspotNetwork) async -> HotspotJoinOutcome {
        lock.withLock { asked.append(network) }
        if let onJoin { await onJoin() }
        if hangs {
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(2)) }
            lock.withLock { cancelledJoins += 1 }
            return .failed
        }
        return outcome
    }
}

actor HookLog {
    private(set) var all: [String] = []
    func add(_ entry: String) { all.append(entry) }
}

final class FakePasteboard: PasswordPasteboard, @unchecked Sendable {
    private let lock = NSLock()
    private var copied: [(String, TimeInterval)] = []
    var all: [(String, TimeInterval)] { lock.withLock { copied } }

    func copy(_ password: Secret, expiresAfter seconds: TimeInterval) async {
        lock.withLock { copied.append((password.revealed, seconds)) }
    }
}

func hotspotInviteURI(hosts: [String] = ["192.168.137.1"], pass: String = "esempio-password") -> String {
    inviteURI(hosts: hosts) + "&wifi_ssid=Regia%20CutManAI&wifi_pass=\(pass)"
}

@MainActor
@Suite("Hotspot regia: join the PC's network when no address answers (T16.22)", .timeLimit(.minutes(1)))
struct HotspotFlowTests {
    private func sent() throws -> PairingRequestSent {
        PairingRequestSent(
            started: PairingStarted(
                pairingID: Secret("P" + String(repeating: "a", count: 21)), matchCode: "4821", status: .pending,
                expiresAt: Date().addingTimeInterval(120)),
            endpoint: try #require(MobileEndpoint(host: "192.168.137.1", port: 8711)))
    }

    private let accepted = PairingStatusOut(status: .accepted, deviceID: "DEV1", label: "CAM2")

    /// A flow whose waits are instant (the clock moves 1 s a wait) unless
    /// `realWaits`: then the by-hand wait really waits, for a nudge.
    private func flow(
        _ service: SequencedPairing, hotspot: FakeHotspot, realWaits: Bool = false, clock: TestClock? = nil,
        byHandLimit: TimeInterval = 600
    ) -> PairingFlow {
        let clock = clock ?? TestClock(Date(timeIntervalSince1970: 2_000_000_000))
        return PairingFlow(
            service: service, pollInterval: .zero, hotspot: hotspot,
            lookAgainEvery: realWaits ? .seconds(3600) : .seconds(3), looksAfterJoin: 2, byHandLimit: byHandLimit,
            now: { clock.now }, uptime: { clock.now.timeIntervalSince1970 },
            sleep: { duration in
                if realWaits && duration > .seconds(2) {
                    try? await Task.sleep(for: duration)
                } else {
                    clock.advance(1)
                    await Task.yield()
                }
            })
    }

    private func waitFor(_ flow: PairingFlow, _ condition: (PairingPhase) -> Bool) async {
        for _ in 0..<2000 where !condition(flow.phase) {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test("the regia answers on the LAN: no join, paired, the hotspot kept for that regia")
    func lanWorks() async throws {
        let service = SequencedPairing([.success(try sent())], status: accepted)
        let hotspot = FakeHotspot(.joined)
        let flow = flow(service, hotspot: hotspot)
        var kept: (HotspotNetwork?, String)?
        flow.onNetworkKnown = { kept = ($0, $1) }
        flow.begin(try PairingInvite(uri: hotspotInviteURI()))
        await flow.settle()
        #expect(flow.phase == .accepted(regiaName: "PC di regia", label: "CAM2"))
        #expect(hotspot.joins.isEmpty)
        #expect(kept?.0?.ssid == "Regia CutManAI" && kept?.1 == String(repeating: "A", count: 43))
    }

    @Test("no address answers: iOS joins the hotspot, the phone looks again, POST /pairing once")
    func joinThenPair() async throws {
        let service = SequencedPairing([.failure(.noAnswer), .failure(.noAnswer), .success(try sent())], status: accepted)
        let flow = flow(service, hotspot: FakeHotspot(.joined))
        flow.begin(try PairingInvite(uri: hotspotInviteURI()))
        #expect(flow.phase == .connecting)
        await flow.settle()
        #expect(flow.phase == .accepted(regiaName: "PC di regia", label: "CAM2"))
        #expect(await service.posts == 1, "the code is sent once")
        #expect(await service.starts == 3, "a quick look after the join found it")
    }

    @Test("while iOS is asked, the by-hand screen is already up")
    func byHandWhileIOSAsks() async throws {
        let service = SequencedPairing([.failure(.noAnswer), .success(try sent())], status: accepted)
        let seen = PhaseBox()
        let hotspot = FakeHotspot(.joined) { seen.phase = seen.flow?.phase }
        let flow = flow(service, hotspot: hotspot)
        seen.flow = flow
        flow.begin(try PairingInvite(uri: hotspotInviteURI()))
        await flow.settle()
        #expect(seen.phase == .joinNetworkByHand(ssid: "Regia CutManAI"))
        #expect(hotspot.joins.map(\.ssid) == ["Regia CutManAI"])
        #expect(hotspot.joins.first?.passphrase.revealed == "esempio-password")
        #expect(flow.phase == .accepted(regiaName: "PC di regia", label: "CAM2"))
    }

    @Test("iOS never answers (Personal Team): no timeout, the user joins by hand and the pairing goes on; the join ends with the attempt")
    func iOSNeverAnswers() async throws {
        let service = SequencedPairing([.failure(.noAnswer)], status: accepted)
        let hotspot = FakeHotspot(.failed, hangs: true)
        let flow = flow(service, hotspot: hotspot, realWaits: true)
        flow.begin(try PairingInvite(uri: hotspotInviteURI()))
        await waitFor(flow) { $0 == .joinNetworkByHand(ssid: "Regia CutManAI") }
        #expect(flow.phase == .joinNetworkByHand(ssid: "Regia CutManAI"), "at once, not after a timeout")
        try await Task.sleep(for: .milliseconds(50))
        #expect(hotspot.cancelled == 0, "iOS still asked while the screen is up")
        await service.set([.success(try sent())])
        flow.networkMayHaveChanged()  // the user joined in Settings
        await flow.settle()
        #expect(flow.phase == .accepted(regiaName: "PC di regia", label: "CAM2"))
        for _ in 0..<200 where hotspot.cancelled == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(hotspot.cancelled == 1, "iOS's join does not outlive the attempt")
        #expect(hotspot.joins.count == 1, "asked once")
    }

    @Test("the join loop's timer looks use the spaced-out hook; a changed network the immediate one")
    func timerLooksSpaced() async throws {
        let service = SequencedPairing(
            [.failure(.noAnswer), .failure(.noAnswer), .failure(.noAnswer), .success(try sent())], status: accepted)
        let flow = flow(service, hotspot: FakeHotspot(.failed))
        let hooks = HookLog()
        flow.beforeRequest = { _ in await hooks.add("now") }
        flow.beforeRequestAgain = { _ in await hooks.add("spaced") }
        flow.begin(try PairingInvite(uri: hotspotInviteURI()))
        await flow.settle()
        #expect(flow.phase == .accepted(regiaName: "PC di regia", label: "CAM2"))
        #expect(await hooks.all == ["now", "spaced", "spaced", "spaced"], "the scan, then each timer look")
    }

    @Test("iOS does not join: by hand; a Wi-Fi change makes the phone look at once, then it pairs")
    func byHandThenNetworkChange() async throws {
        let service = SequencedPairing([.failure(.noAnswer)], status: accepted)
        let flow = flow(service, hotspot: FakeHotspot(.failed), realWaits: true)
        flow.begin(try PairingInvite(uri: hotspotInviteURI(pass: "con%20spazio-1")))
        await waitFor(flow) { $0 == .joinNetworkByHand(ssid: "Regia CutManAI") }
        #expect(flow.phase == .joinNetworkByHand(ssid: "Regia CutManAI"))
        #expect(flow.phase.isActive, "«Annulla» is offered")
        #expect(flow.passwordToJoinByHand?.revealed == "con spazio-1", "for «Mostra» and «Copia password»")
        let before = await service.starts
        // The user joins in Settings; iOS reports the new path.
        await service.set([.success(try sent())])
        flow.networkMayHaveChanged()
        await flow.settle()
        #expect(flow.phase == .accepted(regiaName: "PC di regia", label: "CAM2"))
        #expect(await service.starts == before + 1, "one look, at once (the timer was an hour)")
        #expect(await service.posts == 1)
        #expect(flow.passwordToJoinByHand == nil)
    }

    @Test("by hand: the phone also looks again by itself every few seconds")
    func byHandTimer() async throws {
        let service = SequencedPairing(
            [.failure(.noAnswer), .failure(.noAnswer), .failure(.noAnswer), .success(try sent())], status: accepted)
        let flow = flow(service, hotspot: FakeHotspot(.failed))
        flow.begin(try PairingInvite(uri: hotspotInviteURI()))
        await flow.settle()
        #expect(flow.phase == .accepted(regiaName: "PC di regia", label: "CAM2"))
        #expect(await service.starts == 4)
    }

    @Test("by hand for too long: the attempt ends, with the usual sentence")
    func byHandLimit() async throws {
        let service = SequencedPairing([.failure(.noAnswer)], status: accepted)
        let flow = flow(service, hotspot: FakeHotspot(.failed), byHandLimit: 30)
        flow.isFirstContact = { false }
        flow.begin(try PairingInvite(uri: hotspotInviteURI()))
        await flow.settle()
        #expect(flow.phase == .failed(PairingFailure.noAnswer.message))
        #expect(await service.posts == 0)
    }

    @Test(
        "joined, but the code expired meanwhile (403): «inquadra di nuovo il QR», back to the scanner",
        arguments: [PairingFailure.windowClosed, .codeInvalid])
    func codeExpiredAfterJoin(failure: PairingFailure) async throws {
        let service = SequencedPairing([.failure(.noAnswer), .failure(failure)], status: accepted)
        let flow = flow(service, hotspot: FakeHotspot(.joined))
        var message: String?
        flow.onScanAgain = { message = $0 }
        flow.begin(try PairingInvite(uri: hotspotInviteURI()))
        await flow.settle()
        #expect(message == "Ora sei sulla rete della regia: inquadra di nuovo il QR.")
        #expect(flow.phase == .idle)
    }

    @Test("another key or another server at the QR's addresses (another PC's hotspot at 192.168.137.1): join the QR's network",
          arguments: [PairingFailure.identityMismatch, .notARegia])
    func wrongServerMeansJoin(_ failure: PairingFailure) async throws {
        let service = SequencedPairing([.failure(failure), .success(try sent())], status: accepted)
        let hotspot = FakeHotspot(.joined)
        let flow = flow(service, hotspot: hotspot)
        flow.begin(try PairingInvite(uri: hotspotInviteURI()))
        await flow.settle()
        #expect(hotspot.joins.map(\.ssid) == ["Regia CutManAI"], "never «inquadra un QR nuovo»")
        #expect(flow.phase == .accepted(regiaName: "PC di regia", label: "CAM2"))
    }

    @Test("another key without Wi-Fi keys in the QR: the usual failure, nothing joined")
    func wrongServerWithoutHotspot() async throws {
        let service = SequencedPairing([.failure(.identityMismatch)], status: accepted)
        let hotspot = FakeHotspot(.joined)
        let flow = flow(service, hotspot: hotspot)
        flow.begin(try PairingInvite(uri: inviteURI()))
        await flow.settle()
        #expect(hotspot.joins.isEmpty)
        #expect(flow.phase == .failed(PairingFailure.identityMismatch.message))
    }

    @Test("the same 403 without the hotspot is the usual failure")
    func codeExpiredOnLAN() async throws {
        let service = SequencedPairing([.failure(.windowClosed)], status: accepted)
        let flow = flow(service, hotspot: FakeHotspot(.joined))
        var message: String?
        flow.onScanAgain = { message = $0 }
        flow.begin(try PairingInvite(uri: hotspotInviteURI()))
        await flow.settle()
        #expect(message == nil)
        #expect(flow.phase == .failed(PairingFailure.windowClosed.message))
    }

    @Test("a QR without the hotspot: no answer is a failure, nothing joined")
    func noNetworkInQR() async throws {
        let service = SequencedPairing([.failure(.noAnswer)], status: accepted)
        let hotspot = FakeHotspot(.joined)
        let flow = flow(service, hotspot: hotspot)
        flow.isFirstContact = { false }
        flow.begin(try invite())
        await flow.settle()
        #expect(flow.phase == .failed(PairingFailure.noAnswer.message))
        #expect(hotspot.joins.isEmpty)
    }

    @Test("POST /pairing lost on the way: never sent again, even with the hotspot")
    func postLostIsNotRetried() async throws {
        let service = SequencedPairing([.failure(.unreachable)], status: accepted)
        let hotspot = FakeHotspot(.joined)
        let flow = flow(service, hotspot: hotspot)
        flow.isFirstContact = { false }
        flow.begin(try PairingInvite(uri: hotspotInviteURI()))
        await flow.settle()
        #expect(flow.phase == .failed(PairingFailure.unreachable.message))
        #expect(await service.starts == 1)
        #expect(hotspot.joins.isEmpty)
    }

    @Test("«Annulla» while joining by hand: stops looking")
    func cancelByHand() async throws {
        let service = SequencedPairing([.failure(.noAnswer)], status: accepted)
        let flow = flow(service, hotspot: FakeHotspot(.failed), realWaits: true)
        flow.begin(try PairingInvite(uri: hotspotInviteURI()))
        await waitFor(flow) { $0 == .joinNetworkByHand(ssid: "Regia CutManAI") }
        #expect(flow.cancel())
        await flow.settle()
        let starts = await service.starts
        flow.networkMayHaveChanged()
        try await Task.sleep(for: .milliseconds(50))
        #expect(await service.starts == starts)
        #expect(flow.phase == .idle)
        #expect(flow.passwordToJoinByHand == nil)
    }

    @Test("the password never shows in a phase, a sentence or the scanner message")
    func passwordNeverShown() async throws {
        let service = SequencedPairing([.failure(.noAnswer)], status: accepted)
        let flow = flow(service, hotspot: FakeHotspot(.failed), realWaits: true)
        flow.begin(try PairingInvite(uri: hotspotInviteURI(pass: "segretissima-42")))
        await waitFor(flow) { $0 == .joinNetworkByHand(ssid: "Regia CutManAI") }
        for text in [String(describing: flow.phase), String(reflecting: flow.phase), PairingFlow.rescanOnNetworkMessage] {
            #expect(!text.contains("segretissima"))
        }
        flow.cancel()
        await flow.settle()
    }
}

@MainActor
final class PhaseBox {
    var phase: PairingPhase?
    weak var flow: PairingFlow?
}

@MainActor
@Suite("Hotspot regia in the app model (T16.22)", .serialized, .timeLimit(.minutes(1)))
struct HotspotModelTests {
    private func model(_ h: Harness, service: SequencedPairing, hotspot: FakeHotspot, pasteboard: FakePasteboard)
        -> AppModel
    {
        var deps = h.dependencies()
        deps.makePairingService = { service }
        deps.hotspot = hotspot
        deps.pasteboard = pasteboard
        return AppModel(dependencies: deps)
    }

    private func sent() throws -> PairingRequestSent {
        PairingRequestSent(
            started: PairingStarted(
                pairingID: Secret("P" + String(repeating: "a", count: 21)), matchCode: "4821", status: .pending,
                expiresAt: Date().addingTimeInterval(120)),
            endpoint: try #require(MobileEndpoint(host: "192.168.137.1", port: 8711)))
    }

    @Test("paired through the hotspot: credentials in the Keychain only, «Scollega» wipes them")
    func keptThenWiped() async throws {
        let h = try Harness()
        let service = SequencedPairing(
            [.failure(.noAnswer), .success(try sent())],
            status: PairingStatusOut(status: .accepted, deviceID: "DEV1", label: "CAM2"))
        let model = model(h, service: service, hotspot: FakeHotspot(.joined), pasteboard: FakePasteboard())
        model.scanned(hotspotInviteURI(pass: "segretissima-42"))
        await model.pairing.settle()
        #expect(model.pairing.phase == .accepted(regiaName: "PC di regia", label: "CAM2"))
        #expect(model.regiaHotspot?.ssid == "Regia CutManAI")
        let keys = try h.secrets.keys(withPrefix: HotspotCredentialStore.prefix)
        #expect(keys.count == 1)
        #expect(
            HotspotCredentialStore(store: h.secrets).network(pin: String(repeating: "A", count: 43))?.passphrase.revealed
                == "segretissima-42")
        let shown1 = model.toast.current?.text ?? ""
        #expect(!shown1.contains("segretissima"))

        await model.unpair()
        #expect(try h.secrets.keys(withPrefix: HotspotCredentialStore.prefix).isEmpty)
        #expect(model.regiaHotspot == nil)
    }

    @Test("«Scollega» and a regia that removed the phone: iOS forgets the hotspot too, the credentials go")
    func forgetsTheNetwork() async throws {
        for revoked in [false, true] {
            let h = try Harness()
            try h.savePairing()
            try HotspotCredentialStore(store: h.secrets).save(
                HotspotNetwork(ssid: "Regia CutManAI", passphrase: Secret("esempio-password")),
                pin: String(repeating: "A", count: 43))
            let hotspot = FakeHotspot(.joined)
            var deps = h.dependencies(
                me: revoked ? .failure(.api(APIError(httpStatus: 401, code: .deviceRevoked, message: "x"))) : .success(Harness.me))
            deps.hotspot = hotspot
            let model = AppModel(dependencies: deps)
            await model.start(loop: false)
            if !revoked { await model.unpair() }
            #expect(model.record == nil)
            #expect(hotspot.forgotten == ["Regia CutManAI"], "revoked \(revoked)")
            #expect(try h.secrets.keys(withPrefix: HotspotCredentialStore.prefix).isEmpty)
            #expect(model.regiaHotspot == nil)
        }
    }

    @Test("joining by hand while a paired regia's hotspot is kept: each «Copia password» copies its own")
    func copyActionsSeparate() async throws {
        let h = try Harness()
        try h.savePairing()
        try HotspotCredentialStore(store: h.secrets).save(
            HotspotNetwork(ssid: "Vecchia regia", passphrase: Secret("password-della-regia")),
            pin: String(repeating: "A", count: 43))
        let pasteboard = FakePasteboard()
        let service = SequencedPairing(
            [.failure(.noAnswer)], status: PairingStatusOut(status: .pending, deviceID: nil, label: nil))
        let model = model(h, service: service, hotspot: FakeHotspot(.failed), pasteboard: pasteboard)
        model.scanned(hotspotInviteURI(pass: "password-del-qr"))
        for _ in 0..<2000 {
            if case .joinNetworkByHand = model.pairing.phase { break }
            try? await Task.sleep(for: .milliseconds(5))
        }
        await model.copyJoiningPassword()
        await model.copyRegiaHotspotPassword()
        #expect(pasteboard.all.map(\.0) == ["password-del-qr", "password-della-regia"])
        model.cancelPairing()
        await model.copyJoiningPassword()
        #expect(model.toast.current?.kind == .refused, "nothing being joined: nothing copied")
        #expect(pasteboard.all.count == 2)
    }

    @Test("a new QR without the hotspot forgets the old one")
    func newQRWithoutHotspot() async throws {
        let h = try Harness()
        try HotspotCredentialStore(store: h.secrets).save(
            HotspotNetwork(ssid: "Vecchia", passphrase: Secret("vecchia-password")), pin: "OLD")
        let service = SequencedPairing(
            [.success(try sent())], status: PairingStatusOut(status: .accepted, deviceID: "DEV1", label: "CAM2"))
        let model = model(h, service: service, hotspot: FakeHotspot(.joined), pasteboard: FakePasteboard())
        model.scanned(inviteURI())
        await model.pairing.settle()
        #expect(try h.secrets.keys(withPrefix: HotspotCredentialStore.prefix).isEmpty)
        #expect(model.regiaHotspot == nil)
    }

    @Test("joined, code expired: the scanner opens again with «inquadra di nuovo il QR»")
    func rescan() async throws {
        let h = try Harness()
        let service = SequencedPairing(
            [.failure(.noAnswer), .failure(.windowClosed)],
            status: PairingStatusOut(status: .accepted, deviceID: "DEV1", label: "CAM2"))
        let model = model(h, service: service, hotspot: FakeHotspot(.joined), pasteboard: FakePasteboard())
        model.scanned(hotspotInviteURI())
        await model.pairing.settle()
        #expect(model.isScannerOpen)
        #expect(model.scannerMessage == "Ora sei sulla rete della regia: inquadra di nuovo il QR.")
        #expect(model.pairing.phase == .idle)
    }

    @Test("code expired while the camera records: said now, the scanner only after the stop")
    func rescanWaitsForTheRecording() async throws {
        let h = try Harness()
        let service = SequencedPairing(
            [.failure(.noAnswer), .failure(.windowClosed)],
            status: PairingStatusOut(status: .accepted, deviceID: "DEV1", label: "CAM2"))
        let model = model(h, service: service, hotspot: FakeHotspot(.joined), pasteboard: FakePasteboard())
        model.scanned(hotspotInviteURI())
        model.selectedTab = .camera
        model.isCameraRecording = true
        await model.pairing.settle()
        #expect(!model.isScannerOpen && model.selectedTab == .camera)
        #expect(model.toast.current?.text.contains("quando fermi la registrazione") == true)
        model.isCameraRecording = false
        #expect(model.isScannerOpen)
        #expect(model.scannerMessage == "Ora sei sulla rete della regia: inquadra di nuovo il QR.")
        // Once.
        model.closeScanner()
        model.isCameraRecording = true
        model.isCameraRecording = false
        #expect(!model.isScannerOpen)
    }

    @Test("every opening of the scanner checks the camera again")
    func scannerChecksAgain() throws {
        let model = model(
            try Harness(), service: SequencedPairing([], status: PairingStatusOut(status: .pending, deviceID: nil, label: nil)),
            hotspot: FakeHotspot(.joined), pasteboard: FakePasteboard())
        model.openScanner()
        model.cameraState = .ready
        model.closeScanner()
        model.openScanner()
        #expect(model.cameraState == .checking)
    }

    @Test("«Copia password»: this device's pasteboard for 2 minutes, «Password copiata»")
    func copyPassword() async throws {
        let h = try Harness()
        try h.savePairing()
        try HotspotCredentialStore(store: h.secrets).save(
            HotspotNetwork(ssid: "Regia CutManAI", passphrase: Secret("esempio-password")),
            pin: String(repeating: "A", count: 43))
        let pasteboard = FakePasteboard()
        let model = model(
            h, service: SequencedPairing([.failure(.noAnswer)], status: PairingStatusOut(status: .pending, deviceID: nil, label: nil)),
            hotspot: FakeHotspot(.failed), pasteboard: pasteboard)
        #expect(model.regiaHotspot?.ssid == "Regia CutManAI")
        await model.copyRegiaHotspotPassword()
        #expect(pasteboard.all.map(\.0) == ["esempio-password"])
        #expect(pasteboard.all.first?.1 == 120)
        #expect(model.toast.current?.kind == .done)
        #expect(model.toast.current?.text.hasPrefix("Password copiata") == true)
        let shown2 = model.toast.current?.text ?? ""
        #expect(!shown2.contains("esempio-password"))
    }

    @Test("«Collegati all'hotspot della regia»: iOS asked, then the regia looked for; refused says how by hand")
    func joinFromConnectionScreen() async throws {
        let h = try Harness()
        try h.savePairing()
        try HotspotCredentialStore(store: h.secrets).save(
            HotspotNetwork(ssid: "Regia CutManAI", passphrase: Secret("esempio-password")),
            pin: String(repeating: "A", count: 43))
        let hotspot = FakeHotspot(.failed)
        let model = model(
            h, service: SequencedPairing([.failure(.noAnswer)], status: PairingStatusOut(status: .pending, deviceID: nil, label: nil)),
            hotspot: hotspot, pasteboard: FakePasteboard())
        await model.joinRegiaHotspot()
        #expect(hotspot.joins.map(\.ssid) == ["Regia CutManAI"])
        #expect(model.toast.current?.kind == .refused)
        #expect(model.toast.current?.text.contains("Impostazioni › Wi-Fi › «Regia CutManAI»") == true)
    }
}
