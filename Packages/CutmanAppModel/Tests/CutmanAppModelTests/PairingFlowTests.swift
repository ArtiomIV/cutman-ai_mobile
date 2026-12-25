import CutmanProtocol
import Foundation
import Testing

@testable import CutmanAppModel

/// A regia that answers what the test scripted.
actor ScriptedPairing: PairingService {
    var startResult: Result<PairingRequestSent, PairingFailure>
    var statuses: [Result<PairingStatusOut, MobileAPIError>]
    private(set) var starts = 0
    private(set) var polls = 0

    init(start: Result<PairingRequestSent, PairingFailure>, statuses: [Result<PairingStatusOut, MobileAPIError>]) {
        startResult = start
        self.statuses = statuses
    }

    func start(_ invite: PairingInvite) async -> Result<PairingRequestSent, PairingFailure> {
        starts += 1
        return startResult
    }

    func status(of request: PairingRequestSent, pin: String) async throws -> PairingStatusOut {
        polls += 1
        // The last answer repeats.
        let answer = statuses.count > 1 ? statuses.removeFirst() : statuses[0]
        return try answer.get()
    }
}

@MainActor
final class Captured {
    var record: PairingRecord?
}

/// A clock the test moves by hand.
final class TestClock: @unchecked Sendable {
    // @unchecked: `value` is touched only under `lock`.
    private let lock = NSLock()
    private var value: Date

    init(_ start: Date) {
        value = start
    }

    var now: Date { lock.withLock { value } }

    func advance(_ seconds: TimeInterval) {
        lock.withLock { value = value.addingTimeInterval(seconds) }
    }
}

@MainActor
@Suite("Pairing flow")
struct PairingFlowTests {
    let t0 = Date(timeIntervalSince1970: 2_000_000_000)

    private func sent(expiresIn seconds: TimeInterval = 120) throws -> PairingRequestSent {
        PairingRequestSent(
            started: PairingStarted(
                pairingID: Secret("P" + String(repeating: "a", count: 21)), matchCode: "4821", status: .pending,
                expiresAt: t0.addingTimeInterval(seconds)),
            endpoint: try #require(MobileEndpoint(host: "10.42.0.1", port: 8711)))
    }

    private func status(_ s: PairingStatus, device: String? = nil, label: String? = nil) -> PairingStatusOut {
        PairingStatusOut(status: s, deviceID: device, label: label)
    }

    /// `clock` is the phone's monotonic clock; the wall clock (`now`) is the
    /// same here, so the countdown shown starts at t0 + 120.
    private func flow(_ service: ScriptedPairing, clock: TestClock, tick: TimeInterval = 1.5) -> PairingFlow {
        PairingFlow(
            service: service, pollInterval: .zero, grace: 15, now: { clock.now },
            uptime: { clock.now.timeIntervalSince1970 },
            sleep: { _ in
                clock.advance(tick)
                await Task.yield()
            })
    }

    @Test("pending, pending, accepted: the record keeps the address that answered first")
    func accepted() async throws {
        let clock = TestClock(t0)
        let service = ScriptedPairing(
            start: .success(try sent()),
            statuses: [.success(status(.pending)), .success(status(.pending)),
                .success(status(.accepted, device: "DEV" + String(repeating: "x", count: 19), label: "CAM2"))])
        let flow = flow(service, clock: clock)
        let saved = Captured()
        flow.onAccepted = {
            saved.record = $0
            return true
        }
        flow.begin(try invite())
        #expect(flow.phase == .connecting)
        await flow.settle()
        #expect(flow.phase == .accepted(regiaName: "PC di regia", label: "CAM2"))
        let record = try #require(saved.record)
        #expect(record.hosts == ["10.42.0.1", "192.168.1.20"])
        #expect(record.port == 8711 && record.regiaName == "PC di regia")
        #expect(record.spkiPin == (try invite()).spkiPin)
        #expect(await service.starts == 1, "POST /pairing is never repeated")
        #expect(await service.polls == 3)
        #expect(flow.phase.outcome?.message.contains("Nella serata sei CAM2.") == true)
    }

    /// B5: the production shape the other tests replace (the default
    /// `sleep`, realSleep; the real clocks; the default poll interval; the
    /// § 11.6 hook before the request), all through `begin` as the app runs
    /// it. Not a guard for the Swift 6.2.4 task-allocator abort: that came
    /// from the code generated for `request` while `start` threw through
    /// the existential, and this test passes on that code too. The abort's
    /// own guards are `repairAfterUnpairUsesOneKey` (debug) and the
    /// release package tests in scripts/mac-test.sh.
    @Test("the production defaults (realSleep, real clocks, default poll, the hook) carry a pairing to the end")
    func productionDefaults() async throws {
        let service = ScriptedPairing(
            start: .success(try sent()),
            statuses: [.success(status(.pending)),
                .success(status(.accepted, device: "DEV" + String(repeating: "x", count: 19), label: "CAM2"))])
        let flow = PairingFlow(service: service)
        let hooked = Captured()
        flow.beforeRequest = { _ in
            await Task.yield()
            await PairingFlow.realSleep(.milliseconds(5))
        }
        flow.onAccepted = {
            hooked.record = $0
            return true
        }
        flow.begin(try invite())
        await flow.settle()
        #expect(flow.phase == .accepted(regiaName: "PC di regia", label: "CAM2"))
        #expect(hooked.record != nil)
        #expect(await service.polls == 2)
    }

    @Test("accepted without a label: the regia adds the phone later")
    func acceptedNoLabel() async throws {
        let clock = TestClock(t0)
        let service = ScriptedPairing(
            start: .success(try sent()), statuses: [.success(status(.accepted, device: "DEV1", label: nil))])
        let flow = flow(service, clock: clock)
        flow.begin(try invite())
        await flow.settle()
        #expect(flow.phase == .accepted(regiaName: "PC di regia", label: nil))
        #expect(flow.phase.outcome?.message.contains("In regia ti aggiungeranno alla serata.") == true)
    }

    @Test("the waiting phase shows the 4 digits and the expiry")
    func waiting() async throws {
        let clock = TestClock(t0)
        let service = ScriptedPairing(start: .success(try sent()), statuses: [.success(status(.pending))])
        // A sleep that never returns until cancelled: the flow stays waiting.
        let flow = PairingFlow(
            service: service, pollInterval: .seconds(3600), now: { clock.now },
            sleep: { try? await Task.sleep(for: $0) })
        flow.begin(try invite())
        for _ in 0..<300 where flow.phase == .connecting {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(flow.phase == .waiting(matchCode: "4821", expiresAt: t0.addingTimeInterval(120)))
        #expect(flow.phase.isActive)
        flow.cancel()
        #expect(flow.phase == .idle)
        await flow.settle()
        #expect(flow.phase == .idle, "a cancelled attempt never writes its outcome")
    }

    @Test("rejected and expired end the wait")
    func rejectedExpired() async throws {
        for (answer, end) in [(PairingStatus.rejected, PairingPhase.rejected), (.expired, .expired)] {
            let clock = TestClock(t0)
            let service = ScriptedPairing(
                start: .success(try sent()), statuses: [.success(status(.pending)), .success(status(answer))])
            let flow = flow(service, clock: clock)
            flow.begin(try invite())
            await flow.settle()
            #expect(flow.phase == end)
            #expect(flow.phase.outcome?.role == .stopped)
        }
    }

    @Test("a request gone (404) reads as expired")
    func notFound() async throws {
        let clock = TestClock(t0)
        let gone = MobileAPIError.api(APIError(httpStatus: 404, code: .pairingNotFound, message: "x"))
        let service = ScriptedPairing(start: .success(try sent()), statuses: [.failure(gone)])
        let flow = flow(service, clock: clock)
        flow.begin(try invite())
        await flow.settle()
        #expect(flow.phase == .expired)
    }

    @Test("network hiccups while waiting: keeps polling, expires only after 2 minutes + the grace period")
    func hiccups() async throws {
        let clock = TestClock(t0)
        let service = ScriptedPairing(start: .success(try sent()), statuses: [.failure(.transport(.timedOut))])
        let flow = flow(service, clock: clock, tick: 1)
        flow.begin(try invite())
        await flow.settle()
        #expect(flow.phase == .expired)
        // 120 s on the phone's clock + 15 s of grace, one poll per second.
        let polls = await service.polls
        #expect(polls >= 135 && polls <= 137, "\(polls)")
    }

    @Test("a regia still saying pending past the end: the phone keeps asking (the regia decides), then gives up")
    func pendingForever() async throws {
        let clock = TestClock(t0)
        let service = ScriptedPairing(start: .success(try sent()), statuses: [.success(status(.pending))])
        let flow = flow(service, clock: clock, tick: 5)
        flow.begin(try invite())
        await flow.settle()
        #expect(flow.phase == .expired)
        // 120 + 15 + 300 s, one poll every 5 s.
        let polls = await service.polls
        #expect(polls >= 87 && polls <= 89, "\(polls)")
    }

    @Test(
        "the PC's clock 10 minutes off the phone's: the wait is 2 minutes from the answer either way",
        arguments: [-600.0, 600.0])
    func clockSkew(offset: TimeInterval) async throws {
        // The server's `expires_at` is on its own clock: 10 min behind (already
        // «past» for the phone) or 10 min ahead.
        let clock = TestClock(t0)
        var pending = Array(repeating: Result<PairingStatusOut, MobileAPIError>.success(status(.pending)), count: 60)
        pending.append(.success(status(.accepted, device: "DEV1", label: "CAM2")))
        let service = ScriptedPairing(start: .success(try sent(expiresIn: offset + 120)), statuses: pending)
        let flow = flow(service, clock: clock, tick: 1.5)
        flow.begin(try invite())
        await flow.settle()
        #expect(flow.phase == .accepted(regiaName: "PC di regia", label: "CAM2"), "accepted after 90 s, not expired")

        // A regia that never answers: expired at 120 + 15 s of the phone's
        // clock, whatever the server's clock says.
        let silent = TestClock(t0)
        let gone = ScriptedPairing(
            start: .success(try sent(expiresIn: offset + 120)), statuses: [.failure(.transport(.timedOut))])
        let timed = self.flow(gone, clock: silent, tick: 1)
        timed.begin(try invite())
        await timed.settle()
        #expect(timed.phase == .expired)
        #expect(silent.now.timeIntervalSince(t0) >= 135 && silent.now.timeIntervalSince(t0) <= 137)
    }

    @Test("the countdown runs on the phone's clock: 120 s from the answer")
    func countdownBase() async throws {
        let clock = TestClock(t0)
        let service = ScriptedPairing(start: .success(try sent(expiresIn: -480)), statuses: [.success(status(.pending))])
        let flow = PairingFlow(
            service: service, pollInterval: .seconds(3600), now: { clock.now },
            uptime: { clock.now.timeIntervalSince1970 }, sleep: { try? await Task.sleep(for: $0) })
        flow.begin(try invite())
        for _ in 0..<300 where flow.phase == .connecting {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(flow.phase == .waiting(matchCode: "4821", expiresAt: t0.addingTimeInterval(120)))
        flow.cancel()
    }

    @Test(
        "a pairing that cannot start says why",
        arguments: [
            PairingFailure.unreachable, .identityMismatch, .notARegia, .codeInvalid, .windowClosed, .keyUnavailable,
            .other("La regia dice no."),
        ])
    func startFailures(failure: PairingFailure) async throws {
        let clock = TestClock(t0)
        let service = ScriptedPairing(start: .failure(failure), statuses: [.success(status(.pending))])
        let flow = flow(service, clock: clock)
        flow.begin(try invite())
        await flow.settle()
        #expect(flow.phase == .failed(failure.message))
        #expect(!failure.message.isEmpty)
        #expect(await service.polls == 0)
    }

    @Test("the errors of POST /pairing")
    func postErrors() {
        func api(_ code: APIErrorCode) -> MobileAPIError { .api(APIError(httpStatus: 403, code: code, message: "m")) }
        #expect(PairingFailure(api(.pairingInvalid)) == .codeInvalid)
        #expect(PairingFailure(api(.pairingClosed)) == .windowClosed)
        #expect(PairingFailure(.transport(.timedOut)) == .unreachable)
        #expect(PairingFailure(.serverIdentityMismatch) == .identityMismatch)
        // A code this build knows: our sentence; a newer regia's: as it came.
        #expect(PairingFailure(api(.validationError)) == .other("Richiesta non valida: aggiorna l'app."))
        #expect(PairingFailure(api(.unknown("added_later"))) == .other("m"))
        #expect(PairingFailure.windowClosed.message.contains("2 minuti"))
    }

    @Test("another key while polling: polled again; still there when the time is up, it says why")
    func identityWhilePolling() async throws {
        let clock = TestClock(t0)
        let service = ScriptedPairing(start: .success(try sent()), statuses: [.failure(.serverIdentityMismatch)])
        let flow = flow(service, clock: clock)
        flow.begin(try invite())
        await flow.settle()
        #expect(flow.phase == .failed(PairingFailure.identityMismatch.message))
        #expect(await service.polls > 1, "not the end at the first wrong key (§ 1)")
        #expect(clock.now.timeIntervalSince(t0) >= 135, "only after the request's time and the grace")
    }

    @Test("another key for a moment, then the regia accepts: paired (§ 3, counts as no answer)")
    func identityHiccupWhilePolling() async throws {
        let clock = TestClock(t0)
        let service = ScriptedPairing(
            start: .success(try sent()),
            statuses: [.failure(.serverIdentityMismatch), .failure(.serverIdentityMismatch),
                .success(status(.accepted, device: "DEV" + String(repeating: "x", count: 19), label: "CAM2"))])
        let flow = flow(service, clock: clock)
        flow.onAccepted = { _ in true }
        flow.begin(try invite())
        await flow.settle()
        #expect(flow.phase == .accepted(regiaName: "PC di regia", label: "CAM2"))
    }

    @Test("another key three times in a row: a second line says so, gone at the next answer")
    func otherKeyNote() async throws {
        let clock = TestClock(t0)
        let notes = NoteLog()
        let box = FlowBox()
        let other = Result<PairingStatusOut, MobileAPIError>.failure(.serverIdentityMismatch)
        let service = ScriptedPairing(
            start: .success(try sent()),
            statuses: [other, other, other, other, .success(status(.pending)),
                .success(status(.accepted, device: "DEV" + String(repeating: "x", count: 19), label: "CAM2"))])
        let flow = PairingFlow(
            service: service, pollInterval: .zero, grace: 15, now: { clock.now },
            uptime: { clock.now.timeIntervalSince1970 },
            sleep: { _ in
                clock.advance(1.5)
                await MainActor.run { notes.add(box.flow?.waitingNote) }
                await Task.yield()
            })
        box.flow = flow
        flow.onAccepted = { _ in true }
        flow.begin(try invite())
        await flow.settle()
        let note = PairingFlow.otherKeyNote
        #expect(notes.all == [nil, nil, nil, note, note, nil], "before each poll: \(notes.all)")
        #expect(flow.phase == .accepted(regiaName: "PC di regia", label: "CAM2"))
    }

    @Test("mostly another key, one silence at the very end: the outcome still says «another computer»")
    func otherKeyDominates() async throws {
        let clock = TestClock(t0)
        var statuses = Array(
            repeating: Result<PairingStatusOut, MobileAPIError>.failure(.serverIdentityMismatch), count: 89)
        statuses.append(.failure(.transport(.timedOut)))
        let service = ScriptedPairing(start: .success(try sent()), statuses: statuses)
        let flow = flow(service, clock: clock)
        flow.begin(try invite())
        await flow.settle()
        #expect(flow.phase == .failed(PairingFailure.identityMismatch.message))
        #expect(flow.waitingNote == PairingFlow.otherKeyNote)
    }

    @Test("another key, then only silence until the time is up: expired, not «another computer»")
    func identityThenSilence() async throws {
        let clock = TestClock(t0)
        let service = ScriptedPairing(
            start: .success(try sent()), statuses: [.failure(.serverIdentityMismatch), .failure(.transport(.timedOut))])
        let flow = flow(service, clock: clock)
        flow.begin(try invite())
        await flow.settle()
        #expect(flow.phase == .expired)
    }

    @Test("dismiss only ends an outcome, never a pairing in progress")
    func dismiss() async throws {
        let flow = PairingFlow(service: ScriptedPairing(start: .failure(.unreachable), statuses: []), phase: .rejected)
        flow.dismiss()
        #expect(flow.phase == .idle)
        let busy = PairingFlow(
            service: ScriptedPairing(start: .failure(.unreachable), statuses: []),
            phase: .waiting(matchCode: "1234", expiresAt: t0))
        busy.dismiss()
        #expect(busy.phase.isActive)
    }
}

/// What the flow showed, seen from its `sleep` (before each poll).
@MainActor
final class NoteLog {
    private(set) var all: [String?] = []
    func add(_ note: String?) { all.append(note) }
}

@MainActor
final class FlowBox {
    var flow: PairingFlow?
}
