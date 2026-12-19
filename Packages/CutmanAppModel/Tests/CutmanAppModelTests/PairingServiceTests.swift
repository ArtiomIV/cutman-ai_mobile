import CutmanProtocol
import Foundation
import Testing

@testable import CutmanAppModel

/// One address of a fake regia: what `/health` answers (after a delay) and
/// what it was asked.
final class FakeAddress: PairingAPI, @unchecked Sendable {
    // @unchecked: every field is touched only under `lock`.
    private let lock = NSLock()
    let endpoint: MobileEndpoint
    let pin: String
    private let answer: HealthProbe
    private let delay: Duration
    private var pairingRequests = 0
    private var statusRequests = 0

    init(endpoint: MobileEndpoint, pin: String, answer: HealthProbe, delay: Duration = .zero) {
        self.endpoint = endpoint
        self.pin = pin
        self.answer = answer
        self.delay = delay
    }

    var pairings: Int { lock.withLock { pairingRequests } }
    var polls: Int { lock.withLock { statusRequests } }

    func probe(timeout: TimeInterval) async -> HealthProbe {
        if delay > .zero {
            do {
                try await Task.sleep(for: delay)
            } catch {
                return .unreachable
            }
        }
        return answer
    }

    func requestPairing(_ request: PairingRequest) async -> Result<PairingStarted, MobileAPIError> {
        lock.withLock { pairingRequests += 1 }
        return .success(
            PairingStarted(
                pairingID: Secret("P" + String(repeating: "a", count: 21)), matchCode: "4821", status: .pending,
                expiresAt: Date().addingTimeInterval(120)))
    }

    func status(pairingID: Secret) async -> Result<PairingStatusOut, MobileAPIError> {
        lock.withLock { statusRequests += 1 }
        return .success(PairingStatusOut(status: .pending, deviceID: nil, label: nil))
    }
}

/// Every client the service made, by (host, pin).
final class AddressBook: @unchecked Sendable {
    // @unchecked: `made` is touched only under `lock`.
    private let lock = NSLock()
    private var made: [FakeAddress] = []
    private let answers: @Sendable (String, String) -> (HealthProbe, Duration)

    init(_ answers: @escaping @Sendable (String, String) -> (HealthProbe, Duration)) {
        self.answers = answers
    }

    func make(_ endpoint: MobileEndpoint, _ pin: String) -> any PairingAPI {
        let (answer, delay) = answers(endpoint.host, pin)
        let address = FakeAddress(endpoint: endpoint, pin: pin, answer: answer, delay: delay)
        lock.withLock { made.append(address) }
        return address
    }

    var all: [FakeAddress] { lock.withLock { made } }
}

@Suite("Live pairing service: addresses and pins")
struct PairingServiceTests {
    let device = DeviceDescription(name: "iPhone", osVersion: "26", appVersion: "0.1")

    private func invite(hosts: [String], pin: String = String(repeating: "A", count: 43)) throws -> PairingInvite {
        let items = hosts.map { "host=\($0)" }.joined(separator: "&")
        return try PairingInvite(
            uri: "cutman://pair?v=1&\(items)&port=8711&spki=\(pin)&code=\(String(repeating: "B", count: 21))A&name=PC")
    }

    @Test("every address asked at once: a slow dead one does not hold the regia back; POST /pairing once, to it")
    func parallelProbes() async throws {
        let book = AddressBook { host, _ in
            switch host {
            case "10.0.0.1": (.unreachable, .seconds(2))
            case "10.0.0.2": (.regia, .milliseconds(50))
            default: (.notARegia, .zero)
            }
        }
        let service = LivePairingService(key: TestKey(), device: device, makeClient: book.make)
        let clock = ContinuousClock()
        let started = clock.now
        let sent = try await service.start(try invite(hosts: ["10.0.0.1", "10.0.0.2", "10.0.0.3"])).get()
        #expect(started.duration(to: clock.now) < .seconds(1), "not one after the other")
        #expect(sent.endpoint.host == "10.0.0.2")
        #expect(book.all.map(\.pairings).reduce(0, +) == 1, "the code is sent once")
        #expect(book.all.first { $0.endpoint.host == "10.0.0.2" }?.pairings == 1)
    }

    @Test("no address is the regia: another key beats not-a-regia beats no answer")
    func failurePriority() async throws {
        let cases: [([HealthProbe], PairingFailure)] = [
            ([.unreachable, .notARegia, .identityMismatch], .identityMismatch),
            ([.unreachable, .notARegia], .notARegia),
            ([.unreachable, .unreachable], .noAnswer),  // nothing sent: safe to try again
        ]
        for (answers, expected) in cases {
            let hosts = answers.indices.map { "10.0.1.\($0 + 1)" }
            let book = AddressBook { host, _ in
                (answers[Int(host.split(separator: ".").last!)! - 1], .zero)
            }
            let service = LivePairingService(key: TestKey(), device: device, makeClient: book.make)
            await #expect(throws: expected) { try await service.start(try invite(hosts: hosts)).get() }
            #expect(book.all.map(\.pairings).reduce(0, +) == 0)
        }
    }

    @Test("«Rigenera identità»: the same address with a new pin gets a new pinned client and pairs")
    func newPinSameAddress() async throws {
        let oldPin = String(repeating: "A", count: 43)
        let newPin = String(repeating: "Q", count: 43)
        let book = AddressBook { _, pin in (pin == newPin ? .regia : .identityMismatch, .zero) }
        let service = LivePairingService(key: TestKey(), device: device, makeClient: book.make)
        await #expect(throws: PairingFailure.identityMismatch) {
            try await service.start(try invite(hosts: ["192.168.1.20"], pin: oldPin)).get()
        }
        let sent = try await service.start(try invite(hosts: ["192.168.1.20"], pin: newPin)).get()
        #expect(sent.endpoint.host == "192.168.1.20")
        #expect(book.all.map(\.pin) == [oldPin, newPin], "one client per (address, pin)")
        _ = try await service.status(of: sent, pin: newPin)
        #expect(book.all.last?.polls == 1, "the status goes through the new pin's client")
    }
}
