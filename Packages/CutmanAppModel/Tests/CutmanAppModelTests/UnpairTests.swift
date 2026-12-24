import CutmanProtocol
import CutmanTransfer
import Foundation
import Testing

@testable import CutmanAppModel

/// What `unpairAtRegia` was asked, and what it answers (in order; the last
/// answer repeats).
final class ScriptedUnpairing: @unchecked Sendable {
    // @unchecked: every field is touched only under `lock`.
    private let lock = NSLock()
    private var answers: [Result<Unpaired, MobileAPIError>]
    private var asked: [(deviceID: String, endpoints: [MobileEndpoint])] = []
    let log: EventLog?

    init(_ answers: [Result<Unpaired, MobileAPIError>], log: EventLog? = nil) {
        self.answers = answers
        self.log = log
    }

    var calls: [(deviceID: String, endpoints: [MobileEndpoint])] { lock.withLock { asked } }

    func call(_ pending: PendingUnpair, _ extra: [MobileEndpoint]) -> Result<Unpaired, MobileAPIError> {
        log?.add("unpairAtRegia")
        return lock.withLock {
            asked.append((pending.deviceID, pending.endpoints(firstTrying: extra)))
            return answers.count > 1 ? answers.removeFirst() : answers[0]
        }
    }
}

private func apiError(_ status: Int, _ code: APIErrorCode) -> MobileAPIError {
    .api(APIError(httpStatus: status, code: code, message: "x"))
}

private let revoked = Unpaired(deviceID: "DEV1", status: .revoked)

@MainActor
@Suite("Scollega tells the regia (PROTOCOL.md § 11)", .serialized, .timeLimit(.minutes(1)))
struct UnpairTests {
    let t0 = Date(timeIntervalSince1970: 2_000_000_000)

    private func model(
        _ h: Harness, clock: TestClock, unpairing: ScriptedUnpairing, pairing: ScriptedPairing? = nil
    ) -> AppModel {
        var deps = h.dependencies(pairing: pairing)
        deps.now = { clock.now }
        deps.unpairAtRegia = { pending, extra in unpairing.call(pending, extra) }
        return AppModel(dependencies: deps)
    }

    private func paired(_ h: Harness) throws -> Data {
        try h.savePairing()
        _ = try storedSoftwareKey(in: h.secrets)
        return try #require(try DeviceKeyStore.storedBlob(in: h.secrets))
    }

    // MARK: the outcome of one attempt

    @Test("what each answer means: done, give up, or try again later")
    func outcomes() {
        #expect(UnpairOutcome(.success(revoked)) == .done)
        #expect(UnpairOutcome(.failure(apiError(401, .deviceRevoked))) == .done, "already unpaired")
        #expect(UnpairOutcome(.failure(apiError(401, .deviceUnknown))) == .done, "the regia forgot the phone")
        #expect(UnpairOutcome(.failure(apiError(401, .signatureInvalid))) == .giveUp)
        #expect(UnpairOutcome(.failure(apiError(404, .notFound))) == .giveUp, "a regia older than v1.1")
        #expect(UnpairOutcome(.failure(apiError(405, .methodNotAllowed))) == .giveUp)
        #expect(UnpairOutcome(.failure(apiError(404, .unknown("")))) == .giveUp, "a 404 that is not the error shape")
        #expect(
            UnpairOutcome(.failure(.serverIdentityMismatch)) == .retryLater,
            "another key at the address: maybe another regia on the same IP (a Windows hotspot), never a give-up")
        #expect(UnpairOutcome(.failure(.invalidArgument("device key"))) == .giveUp)
        // The session renewal already happened inside SessionClient: a second refusal waits.
        #expect(UnpairOutcome(.failure(apiError(401, .tokenInvalid))) == .retryLater)
        #expect(UnpairOutcome(.failure(apiError(401, .sessionExpired))) == .retryLater)
        #expect(UnpairOutcome(.failure(apiError(408, .requestTimeout))) == .retryLater)
        #expect(UnpairOutcome(.failure(apiError(500, .internalError))) == .retryLater)
        #expect(UnpairOutcome(.failure(apiError(503, .serverBusy))) == .retryLater)
        #expect(UnpairOutcome(.failure(.transport(.timedOut))) == .retryLater)
        #expect(UnpairOutcome(.failure(.invalidResponse(httpStatus: 200))) == .retryLater)
    }

    @Test("the pauses grow, then stay at half an hour")
    func pauses() {
        let pauses = (1...9).map { PendingUnpair.pause(afterAttempt: $0) }
        #expect(pauses == [30, 60, 120, 300, 600, 1800, 1800, 1800, 1800])
        #expect(PendingUnpair.pause(afterAttempt: 0) == 30)
    }

    @Test("the kept record never prints the key")
    func noKeyInDescription() throws {
        let pending = PendingUnpair(record: Harness.record(), keyBlob: Data([2, 0xAB, 0xCD, 0xEF]), since: t0)
        for text in [String(describing: pending), String(reflecting: pending), "\(pending)"] {
            #expect(text.contains("<private>"), "\(text)")
            #expect(!text.lowercased().contains("abcdef") && !text.contains("keyBlob"), "\(text)")
        }
    }

    // MARK: Scollega

    @Test("regia unreachable: the phone forgets at once, the screen never waits, the retry is kept apart")
    func unreachableKeepsTheRetry() async throws {
        let h = try Harness()
        let blob = try paired(h)
        try h.secrets.set("session", for: Harness.record().sessionTokenKey)
        try h.secrets.set("token", for: "upload-token.U1")
        let clock = TestClock(t0)
        let unpairing = ScriptedUnpairing([.failure(.transport(.cannotConnectToHost))])
        let model = model(h, clock: clock, unpairing: unpairing)
        await model.start(loop: false)
        let gate = TestGate()
        h.regia.set(unpairGate: gate)
        h.regia.set(unpair: .failure(.transport(.timedOut)))
        let running = Task { await model.unpair() }
        try await waitUntil { await gate.reached }
        // While the regia is being told: everything local is already gone.
        #expect(model.record == nil && model.connection == .notPaired)
        #expect(!model.isUnpairing, "the button does not wait for the network")
        #expect(PairingRecordStore(store: h.secrets).load() == nil)
        #expect(try h.secrets.data(for: DeviceKeyStore.storageKey) == nil, "the device key slot is empty")
        #expect(try h.secrets.keys(withPrefix: SessionClient.tokenStorageKey).isEmpty)
        #expect(try h.secrets.keys(withPrefix: "upload-token.").isEmpty)
        #expect(model.toast.current?.text == "Telefono scollegato. Lo dico alla regia…")
        await gate.open()
        await running.value

        let kept = try #require(model.pendingUnpairings.first)
        #expect(model.pendingUnpairings.count == 1)
        #expect(kept.deviceID == "DEV1" && kept.spkiPin == Harness.record().spkiPin)
        #expect(kept.hosts == Harness.record().hosts && kept.port == 8711)
        #expect(kept.keyBlob == blob, "the old key, moved, only for the retry")
        #expect(try kept.deviceKey().publicKeyDER == (try DeviceKeyStore.key(fromStoredBlob: blob)).publicKeyDER)
        #expect(kept.attempts == 1)
        #expect(kept.nextAttemptAt == t0.addingTimeInterval(30))
        #expect(model.toast.current?.text.contains("glielo dico appena torna raggiungibile") == true)
        #expect(h.regia.closed, "the held session ends after its attempt")
        #expect(unpairing.calls.isEmpty, "the first attempt used the session still held")
    }

    @Test("retry later: not before the pause (unless forced), then done and the record goes with its key")
    func retryLaterThenDone() async throws {
        let h = try Harness()
        _ = try paired(h)
        let clock = TestClock(t0)
        let unpairing = ScriptedUnpairing([.failure(.transport(.timedOut)), .failure(apiError(401, .deviceRevoked))])
        let model = model(h, clock: clock, unpairing: unpairing)
        await model.start(loop: false)
        h.regia.set(unpair: .failure(.transport(.timedOut)))
        await model.unpair()
        #expect(model.pendingUnpairings.first?.attempts == 1)

        clock.advance(10)
        await model.retryUnpairings(force: false)
        #expect(unpairing.calls.isEmpty, "the pause is not over")

        clock.advance(25)
        await model.retryUnpairings(force: false)
        #expect(unpairing.calls.count == 1)
        let second = try #require(model.pendingUnpairings.first)
        #expect(second.attempts == 2)
        #expect(second.nextAttemptAt == t0.addingTimeInterval(35 + 60), "a longer pause")

        // A forced try (launch, foreground, Wi-Fi change) right after
        // another try waits for `eventSpacing` (no burst)...
        clock.advance(1)
        await model.retryUnpairings(force: true)
        #expect(unpairing.calls.count == 1)
        // ...then goes, whatever the pause says.
        clock.advance(PendingUnpair.eventSpacing - 1)
        await model.retryUnpairings(force: true)
        #expect(unpairing.calls.count == 2)
        #expect(unpairing.calls.last?.deviceID == "DEV1")
        #expect(model.pendingUnpairings.isEmpty, "device_revoked means done (§ 11.3)")
        #expect(!h.memorySecrets.keys.contains { $0.hasPrefix(PendingUnpair.storagePrefix) }, "the old key is gone too")
    }

    /// A paired phone with its regia's hotspot kept, `DELETE /me` held by
    /// `gate` (the first, with the session) and `unpairing` after.
    private func hotspotEvening(_ h: Harness, clock: TestClock, unpairing: ScriptedUnpairing, log: EventLog)
        throws -> (AppModel, FakeHotspot)
    {
        _ = try paired(h)
        try HotspotCredentialStore(store: h.secrets).save(
            HotspotNetwork(ssid: "Regia CutManAI", passphrase: Secret("esempio-password")),
            pin: String(repeating: "A", count: 43))
        let hotspot = FakeHotspot(.joined, onForget: { log.add("forget \($0)") })
        var deps = h.dependencies()
        deps.now = { clock.now }
        deps.unpairAtRegia = { pending, extra in
            log.add("unpairAtRegia")
            return unpairing.call(pending, extra)
        }
        deps.hotspot = hotspot
        return (AppModel(dependencies: deps), hotspot)
    }

    @Test("«Scollega» on a hotspot evening: iOS forgets the hotspot only after the first DELETE /me ended")
    func hotspotForgottenAfterTheDelete() async throws {
        let h = try Harness()
        let log = EventLog()
        let (model, hotspot) = try hotspotEvening(h, clock: TestClock(t0), unpairing: ScriptedUnpairing([]), log: log)
        await model.start(loop: false)
        let gate = TestGate()
        h.regia.set(unpairGate: gate)
        let unpairing = Task { await model.unpair() }
        for _ in 0..<400 where !(await gate.reached) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await gate.reached)
        #expect(hotspot.forgotten.isEmpty, "the DELETE travels on that network")
        #expect(try h.secrets.keys(withPrefix: HotspotCredentialStore.prefix).isEmpty, "the password is gone from the app")
        await gate.open()
        await unpairing.value
        #expect(model.pendingUnpairings.isEmpty)
        #expect(hotspot.forgotten == ["Regia CutManAI"], "then iOS forgets it")
    }

    @Test("«Scollega» on a hotspot evening, the regia out of reach: iOS keeps the hotspot until the retry tells it")
    func hotspotKeptUntilTold() async throws {
        let h = try Harness()
        let log = EventLog()
        let clock = TestClock(t0)
        let (model, hotspot) = try hotspotEvening(h, clock: clock, unpairing: ScriptedUnpairing([.success(revoked)]), log: log)
        await model.start(loop: false)
        h.regia.set(unpair: .failure(.transport(.timedOut)))
        await model.unpair()
        #expect(hotspot.forgotten.isEmpty, "the retry travels on it")
        #expect(model.pendingUnpairings.first?.hotspotSSIDs == ["Regia CutManAI"])
        #expect(try h.secrets.keys(withPrefix: HotspotCredentialStore.prefix).isEmpty)
        clock.advance(PendingUnpair.pause(afterAttempt: 1) + 1)
        await model.retryUnpairings(force: false)
        #expect(model.pendingUnpairings.isEmpty)
        #expect(log.all == ["unpairAtRegia", "forget Regia CutManAI"], "\(log.all)")
    }

    @Test("the regia still out of reach a day after «Scollega»: iOS forgets the hotspot all the same")
    func hotspotKeptAtMostADay() async throws {
        let h = try Harness()
        let log = EventLog()
        let clock = TestClock(t0)
        let unpairing = ScriptedUnpairing([.failure(.transport(.timedOut))])
        let (model, hotspot) = try hotspotEvening(h, clock: clock, unpairing: unpairing, log: log)
        await model.start(loop: false)
        h.regia.set(unpair: .failure(.transport(.timedOut)))
        await model.unpair()
        clock.advance(PendingUnpair.hotspotKeptFor - 60)
        await model.retryUnpairings(force: true)
        #expect(hotspot.forgotten.isEmpty, "within the day: kept")
        clock.advance(120)
        await model.retryUnpairings(force: true)
        #expect(hotspot.forgotten == ["Regia CutManAI"])
        let kept = try #require(model.pendingUnpairings.first, "the regia is still to be told")
        #expect(kept.hotspotSSIDs == [])
        clock.advance(PendingUnpair.pause(afterAttempt: .max) + 1)
        await model.retryUnpairings(force: true)
        #expect(hotspot.forgotten == ["Regia CutManAI"], "once")
    }

    @Test("a clock set back never leaves an unpairing waiting for ever")
    func clockSetBack() async throws {
        let h = try Harness()
        _ = try paired(h)
        let clock = TestClock(t0)
        let unpairing = ScriptedUnpairing([.failure(.transport(.timedOut)), .failure(.transport(.timedOut))])
        let model = model(h, clock: clock, unpairing: unpairing)
        await model.start(loop: false)
        h.regia.set(unpair: .failure(.transport(.timedOut)))
        await model.unpair()
        #expect(model.pendingUnpairings.first?.lastAttemptAt == t0)
        // The phone's clock goes back a day: the last try is «in the future».
        clock.advance(-86_400)
        await model.retryUnpairings(force: true)
        #expect(unpairing.calls.count == 1, "an event try goes")
        await model.retryUnpairings(force: false)
        clock.advance(1)
        await model.retryUnpairings(force: false)
        #expect(unpairing.calls.count == 1, "the new pause counts from now")
        clock.advance(PendingUnpair.pause(afterAttempt: .max))
        await model.retryUnpairings(force: false)
        #expect(unpairing.calls.count == 2, "never a day's wait for a 30 s pause")
    }

    @Test("forced tries (launch, foreground, each Wi-Fi change) never lengthen the pause and never come in a burst")
    func eventTriesRateLimited() async throws {
        let h = try Harness()
        _ = try paired(h)
        let clock = TestClock(t0)
        let unpairing = ScriptedUnpairing([.failure(.transport(.timedOut))])
        let model = model(h, clock: clock, unpairing: unpairing)
        await model.start(loop: false)
        let launches = unpairing.calls.count
        h.regia.set(unpair: .failure(.transport(.timedOut)))
        await model.unpair()
        #expect(model.pendingUnpairings.first?.attempts == 1)
        // A burst of network changes within the spacing: one try at most.
        clock.advance(5)
        for _ in 0..<5 {
            await model.retryUnpairings(force: true)
            clock.advance(1)
        }
        #expect(unpairing.calls.count - launches <= 1, "\(unpairing.calls.count - launches) tries")
        #expect(model.pendingUnpairings.first?.attempts == 1, "forced tries do not lengthen the pause")
        // Past the spacing: one more forced try, still not counted.
        clock.advance(PendingUnpair.eventSpacing)
        let before = unpairing.calls.count
        await model.retryUnpairings(force: true)
        #expect(unpairing.calls.count == before + 1)
        #expect(model.pendingUnpairings.first?.attempts == 1)
    }

    @Test("ANOTHER regia answers at the same address (its own key): the record stays, tried again later")
    func anotherRegiaAtTheSameAddress() async throws {
        let h = try Harness()
        _ = try paired(h)
        let clock = TestClock(t0)
        let unpairing = ScriptedUnpairing([.failure(.serverIdentityMismatch), .success(revoked)])
        let model = model(h, clock: clock, unpairing: unpairing)
        await model.start(loop: false)
        h.regia.set(unpair: .failure(.serverIdentityMismatch))
        await model.unpair()
        #expect(model.pendingUnpairings.count == 1, "kept")
        #expect(model.pendingUnpairings.first?.attempts == 1)
        clock.advance(31)
        await model.retryUnpairings(force: false)
        #expect(unpairing.calls.count == 1)
        #expect(model.pendingUnpairings.first?.attempts == 2, "still kept")
        clock.advance(61)
        await model.retryUnpairings(force: false)
        #expect(model.pendingUnpairings.isEmpty, "the pinned regia, back: done")
    }

    @Test("a regia that answers device_revoked to the held session: done at once")
    func heldSessionRevoked() async throws {
        let h = try Harness()
        _ = try paired(h)
        let unpairing = ScriptedUnpairing([.success(revoked)])
        let model = model(h, clock: TestClock(t0), unpairing: unpairing)
        await model.start(loop: false)
        h.regia.set(unpair: .failure(apiError(401, .deviceRevoked)))
        await model.unpair()
        #expect(model.pendingUnpairings.isEmpty)
        #expect(h.memorySecrets.keys.isEmpty, "nothing of the pairing left")
        #expect(model.toast.current?.text.contains("anche in regia") == true)
    }

    @Test(
        "give up: signature_invalid, an old regia (404/405): the record goes, the toast says so",
        arguments: [
            apiError(401, .signatureInvalid), apiError(404, .notFound), apiError(405, .methodNotAllowed),
        ])
    func giveUp(error: MobileAPIError) async throws {
        let h = try Harness()
        _ = try paired(h)
        let model = model(h, clock: TestClock(t0), unpairing: ScriptedUnpairing([.success(revoked)]))
        await model.start(loop: false)
        h.regia.set(unpair: .failure(error))
        await model.unpair()
        #expect(model.pendingUnpairings.isEmpty)
        #expect(model.toast.current?.text.contains("va tolto a mano") == true)
    }

    @Test("at launch, an unpairing left from before is retried; one older than 180 days just goes")
    func atLaunch() async throws {
        let h = try Harness()
        let store = PendingUnpairStore(store: h.secrets)
        try store.save(PendingUnpair(record: Harness.record(deviceID: "OLD1"), keyBlob: Data([2, 1]), since: t0))
        try store.save(
            PendingUnpair(
                record: Harness.record(deviceID: "OLD2", pin: String(repeating: "Q", count: 43)), keyBlob: Data([2, 2]),
                since: t0.addingTimeInterval(-181 * 24 * 3600)))
        let unpairing = ScriptedUnpairing([.success(revoked)])
        let model = model(h, clock: TestClock(t0), unpairing: unpairing)
        await model.start(loop: false)
        #expect(unpairing.calls.map { $0.deviceID } == ["OLD1"])
        #expect(model.pendingUnpairings.isEmpty)
        #expect(model.usesRegia && h.prefs.usesRegia == true, "it was paired")
    }

    @Test("§ 11.6: a QR of the regia this phone left untold: DELETE /me first, at the QR's addresses, then pairing")
    func beforePairingAgain() async throws {
        let h = try Harness()
        let log = EventLog()
        try PendingUnpairStore(store: h.secrets).save(
            PendingUnpair(record: Harness.record(deviceID: "OLD1"), keyBlob: Data([2, 1]), since: t0))
        let unpairing = ScriptedUnpairing([.success(revoked)], log: log)
        let service = try Harness.accepting(deviceID: "DEV2")
        var deps = h.dependencies(pairing: service)
        deps.now = { TestClock(t0).now }
        deps.unpairAtRegia = { pending, extra in unpairing.call(pending, extra) }
        deps.makePairingService = {
            log.add("pairingStart")
            return service
        }
        let model = AppModel(dependencies: deps)
        // Not started: no launch retry, only the one before pairing.
        model.scanned(inviteURI(hosts: ["10.0.0.7"]))
        await model.pairing.settle()
        #expect(log.all == ["unpairAtRegia", "pairingStart"], "\(log.all)")
        let asked = try #require(unpairing.calls.first)
        #expect(asked.endpoints.first?.host == "10.0.0.7", "the QR's address first")
        #expect(asked.endpoints.map(\.host).contains("192.168.1.20"), "then the kept ones")
        #expect(model.pendingUnpairings.isEmpty)
        #expect(model.pairing.phase == .accepted(regiaName: "PC di regia", label: "CAM2"))
    }

    @Test("§ 11.6 on the hotspot (T16.22): told again once on the regia's network, before the request")
    func beforePairingOnTheHotspot() async throws {
        let h = try Harness()
        let log = EventLog()
        try PendingUnpairStore(store: h.secrets).save(
            PendingUnpair(record: Harness.record(deviceID: "OLD1"), keyBlob: Data([2, 1]), since: t0))
        // Off the regia's network first: the unpairing cannot reach it.
        let unpairing = ScriptedUnpairing([.failure(.transport(.cannotConnectToHost)), .success(revoked)], log: log)
        let sent = PairingRequestSent(
            started: PairingStarted(
                pairingID: Secret("P" + String(repeating: "a", count: 21)), matchCode: "4821", status: .pending,
                expiresAt: t0.addingTimeInterval(120)),
            endpoint: try #require(MobileEndpoint(host: "192.168.137.1", port: 8711)))
        let service = SequencedPairing(
            [.failure(.noAnswer), .success(sent)],
            status: PairingStatusOut(status: .accepted, deviceID: "DEV2", label: "CAM1"))
        var deps = h.dependencies()
        deps.now = { TestClock(self.t0).now }
        deps.unpairAtRegia = { pending, extra in unpairing.call(pending, extra) }
        deps.makePairingService = {
            log.add("pairingStart")
            return service
        }
        deps.hotspot = FakeHotspot(.joined) { log.add("join") }
        let model = AppModel(dependencies: deps)
        model.scanned(hotspotInviteURI())
        await model.pairing.settle()
        #expect(log.all == ["unpairAtRegia", "pairingStart", "join", "unpairAtRegia", "pairingStart"], "\(log.all)")
        #expect(await service.posts == 1)
        #expect(model.pendingUnpairings.isEmpty, "told before the request went out")
        #expect(model.pairing.phase == .accepted(regiaName: "PC di regia", label: "CAM1"))
    }

    @Test("paired again on the same hotspot: the old unpairing, told first, never makes iOS forget it")
    func repairOnTheSameHotspot() async throws {
        let h = try Harness()
        try PendingUnpairStore(store: h.secrets).save(
            PendingUnpair(
                record: Harness.record(deviceID: "OLD1"), keyBlob: Data([2, 1]), since: t0,
                hotspotSSIDs: ["Regia CutManAI"]))
        let unpairing = ScriptedUnpairing([.success(revoked)])
        let sent = PairingRequestSent(
            started: PairingStarted(
                pairingID: Secret("P" + String(repeating: "a", count: 21)), matchCode: "4821", status: .pending,
                expiresAt: t0.addingTimeInterval(120)),
            endpoint: try #require(MobileEndpoint(host: "192.168.137.1", port: 8711)))
        let service = SequencedPairing([.success(sent)], status: PairingStatusOut(status: .accepted, deviceID: "DEV2", label: "CAM1"))
        let hotspot = FakeHotspot(.joined)
        var deps = h.dependencies()
        deps.now = { TestClock(self.t0).now }
        deps.unpairAtRegia = { pending, extra in unpairing.call(pending, extra) }
        deps.makePairingService = { service }
        deps.hotspot = hotspot
        let model = AppModel(dependencies: deps)
        model.scanned(hotspotInviteURI())
        await model.pairing.settle()
        #expect(unpairing.calls.count == 1, "told before the request")
        #expect(model.pendingUnpairings.isEmpty)
        #expect(hotspot.forgotten.isEmpty, "the phone is on that network: \(hotspot.forgotten)")
        #expect(model.pairing.phase == .accepted(regiaName: "PC di regia", label: "CAM1"))
    }

    @Test("§ 11.6 only for the same regia (pin); another regia's QR pairs at once")
    func otherRegiaPairsAtOnce() async throws {
        let h = try Harness()
        try PendingUnpairStore(store: h.secrets).save(
            PendingUnpair(
                record: Harness.record(deviceID: "OLD1", pin: String(repeating: "Q", count: 43)), keyBlob: Data([2, 1]),
                since: t0))
        let unpairing = ScriptedUnpairing([.success(revoked)])
        let model = model(h, clock: TestClock(t0), unpairing: unpairing, pairing: try Harness.accepting())
        model.scanned(inviteURI())
        await model.pairing.settle()
        #expect(unpairing.calls.isEmpty)
        #expect(model.pendingUnpairings.count == 1)
        #expect(model.pairing.phase == .accepted(regiaName: "PC di regia", label: "CAM2"))
    }

    @Test("§ 11.6: the regia still cannot be told: pairing goes on, the record stays for later")
    func beforePairingStillUntold() async throws {
        let h = try Harness()
        try PendingUnpairStore(store: h.secrets).save(
            PendingUnpair(record: Harness.record(deviceID: "OLD1"), keyBlob: Data([2, 1]), since: t0))
        let unpairing = ScriptedUnpairing([.failure(apiError(500, .internalError))])
        let model = model(h, clock: TestClock(t0), unpairing: unpairing, pairing: try Harness.accepting())
        model.scanned(inviteURI())
        await model.pairing.settle()
        #expect(unpairing.calls.count == 1)
        #expect(model.pendingUnpairings.first?.attempts == 1)
        #expect(model.pairing.phase == .accepted(regiaName: "PC di regia", label: "CAM2"))
    }

    @Test("a phone the regia revoked by itself keeps nothing to tell it")
    func revokedByTheRegia() async throws {
        let h = try Harness()
        _ = try paired(h)
        let model = model(h, clock: TestClock(t0), unpairing: ScriptedUnpairing([.success(revoked)]))
        h.regia.set(me: .failure(apiError(401, .deviceRevoked)))
        await model.start(loop: false)
        #expect(model.connection == .pairingLost)
        #expect(model.pendingUnpairings.isEmpty)
        #expect(h.memorySecrets.keys.isEmpty)
    }

    private func waitUntil(_ condition: @MainActor () async -> Bool) async throws {
        for _ in 0..<300 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("condition never became true")
    }
}
