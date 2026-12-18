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

    func start(_ invite: PairingInvite) async throws -> PairingRequestSent {
        starts += 1
        return try startResult.get()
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

    private func flow(_ service: ScriptedPairing, clock: TestClock, tick: TimeInterval = 1.5) -> PairingFlow {
        PairingFlow(
            service: service, pollInterval: .zero, grace: 15, now: { clock.now },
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
        flow.onAccepted = { saved.record = $0 }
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

    @Test("network hiccups while waiting: keeps polling, expires only after the grace period")
    func hiccups() async throws {
        let clock = TestClock(t0)
        let service = ScriptedPairing(
            start: .success(try sent(expiresIn: 10)), statuses: [.failure(.transport(.timedOut))])
        let flow = flow(service, clock: clock, tick: 1)
        flow.begin(try invite())
        await flow.settle()
        #expect(flow.phase == .expired)
        // 10 s to the expiry + 15 s of grace, one poll per second.
        #expect(await service.polls >= 25)
    }

    @Test("a regia that stays pending past the end expires on the phone too")
    func pendingForever() async throws {
        let clock = TestClock(t0)
        let service = ScriptedPairing(start: .success(try sent(expiresIn: 5)), statuses: [.success(status(.pending))])
        let flow = flow(service, clock: clock, tick: 2)
        flow.begin(try invite())
        await flow.settle()
        #expect(flow.phase == .expired)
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
        #expect(PairingFailure(api(.validationError)) == .other("m"))
        #expect(PairingFailure.windowClosed.message.contains("2 minuti"))
    }

    @Test("a wrong key while polling stops with the reason")
    func identityWhilePolling() async throws {
        let clock = TestClock(t0)
        let service = ScriptedPairing(start: .success(try sent()), statuses: [.failure(.serverIdentityMismatch)])
        let flow = flow(service, clock: clock)
        flow.begin(try invite())
        await flow.settle()
        #expect(flow.phase == .failed(PairingFailure.identityMismatch.message))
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
