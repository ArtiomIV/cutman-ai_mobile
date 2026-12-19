import CutmanProtocol
import Foundation
import Testing

@testable import CutmanTransfer

/// 20 MiB + a bit in 8 MiB parts: three parts, the last one short.
private let fileSize = Int(20 * mib) + 4321

/// PROTOCOL.md § 1: after a network error on a part, `GET /uploads/{id}`
/// first, then `GET /me` if the upload still receives, and only then the
/// part again.
@Suite("A network error on a part: ask the regia before resending", .timeLimit(.minutes(1)))
struct PartNetworkErrorTests {
    private func sending(_ env: TestEnvironment) async throws -> (
        TransferCoordinator, FakePartTransport, TransferItem, String
    ) {
        let (coordinator, transport) = try await env.launch()
        let data = testBytes(count: fileSize)
        let item = try await coordinator.enqueue(env.video(size: Int64(data.count)))
        let ready = try await coordinator.prepare(item.id, from: MemoryChunkSource(data: data, chunkSize: 700_001))
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        await transport.deliver(uploadID, 0)
        await env.settle()
        return (coordinator, transport, ready, uploadID)
    }

    private func item(_ coordinator: TransferCoordinator, _ id: UUID) async throws -> TransferItem {
        try #require(try await coordinator.store.item(id))
    }

    private static let lost = PartFailure.transport(.networkConnectionLost)

    @Test("the answer was lost but the part is in: confirmed from the status, never sent again")
    func answerLost() async throws {
        let env = TestEnvironment()
        let (coordinator, transport, ready, uploadID) = try await sending(env)
        let (status, me) = (await env.regia.statusCalls, await env.regia.meCalls)
        await transport.deliverLosingAnswer(uploadID, 1, with: Self.lost)
        await env.settle()
        let now = try await item(coordinator, ready.id)
        #expect(now.state == .sending)
        #expect(now.confirmedParts.contains(1), "the status says the regia has it")
        let seen1 = await env.regia.statusCalls
        #expect(seen1 == status + 1)
        let seen2 = await env.regia.meCalls
        #expect(seen2 == me, "the status settled it: no /me")
        let seen3 = await transport.startCalls
        #expect(seen3 == [[0, 1, 2]], "part 1 never sent twice")
        #expect(!env.staging.existingParts(for: ready.id).contains(1), "its file is gone from the phone")

        await env.drive(transport)
        #expect(try await item(coordinator, ready.id).state == .delivered)
    }

    @Test("the part did not arrive: status, then /me, then that part alone again")
    func notArrived() async throws {
        let env = TestEnvironment()
        let (coordinator, transport, ready, uploadID) = try await sending(env)
        let (status, me) = (await env.regia.statusCalls, await env.regia.meCalls)
        await transport.fail(uploadID, 1, with: Self.lost)
        let seen4 = await env.regia.statusCalls
        #expect(seen4 == status, "nothing asked before the wait")
        await env.settle()
        let seen5 = await env.regia.statusCalls
        #expect(seen5 == status + 1)
        let seen6 = await env.regia.meCalls
        #expect(seen6 == me + 1)
        let seen7 = await transport.startCalls
        #expect(seen7 == [[0, 1, 2], [1]])
        #expect(env.scheduler.waits == [env.configuration.retryDelay])
        await env.drive(transport)
        #expect(try await item(coordinator, ready.id).state == .delivered)
    }

    @Test("a garbled answer counts as a network error too")
    func invalidResponse() async throws {
        let env = TestEnvironment()
        let (coordinator, transport, _, uploadID) = try await sending(env)
        defer { withExtendedLifetime(coordinator) {} }  // the transport holds it weakly
        let status = await env.regia.statusCalls
        await transport.deliverLosingAnswer(uploadID, 1, with: .invalidResponse)
        await env.settle()
        let seen8 = await env.regia.statusCalls
        #expect(seen8 == status + 1)
        let seen9 = await transport.startCalls
        #expect(seen9 == [[0, 1, 2]])
    }

    @Test("an answer that came (408) is not a lost one: no status asked, the part again")
    func answeredRefusal() async throws {
        let env = TestEnvironment()
        let (coordinator, transport, _, uploadID) = try await sending(env)
        defer { withExtendedLifetime(coordinator) {} }  // the transport holds it weakly
        let (status, me) = (await env.regia.statusCalls, await env.regia.meCalls)
        await transport.fail(uploadID, 1, with: .api(ContractFixtures.error(.requestTimeout)))
        await env.settle()
        let seen10 = await env.regia.statusCalls
        #expect(seen10 == status)
        let seen11 = await env.regia.meCalls
        #expect(seen11 == me)
        let seen12 = await transport.startCalls
        #expect(seen12 == [[0, 1, 2], [1]])
    }

    @Test("taken out of the evening meanwhile: the item waits «non nella serata», parts kept, nothing resent")
    func takenOut() async throws {
        let env = TestEnvironment()
        let (coordinator, transport, ready, uploadID) = try await sending(env)
        await env.regia.set(
            me: MeOut(
                deviceID: "nZD7qyLolFzSogA0227i5w", deviceName: "iPhone di prova", label: nil, assigned: false,
                event: EventRef(eventID: "evt_1", name: "Serata")))
        await transport.fail(uploadID, 1, with: Self.lost)
        await env.settle()
        var now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped && now.stopReason == .notAssigned)
        #expect(now.stopReason?.clearsByItself == true)
        let seen13 = await transport.startCalls
        #expect(seen13 == [[0, 1, 2]], "no part sent to be refused")
        #expect(await transport.pending().isEmpty, "part 2 taken back too")
        #expect(env.staging.existingParts(for: ready.id) == [1, 2])

        // Added back: the queue resumes the same upload, only what is missing.
        await env.regia.set(
            me: MeOut(
                deviceID: "nZD7qyLolFzSogA0227i5w", deviceName: "iPhone di prova", label: "CAM1", assigned: true,
                event: EventRef(eventID: "evt_1", name: "Serata")))
        try await coordinator.retryWaiting()
        await env.settle()
        now = try await item(coordinator, ready.id)
        #expect(now.uploadID == uploadID)
        #expect(Set(await transport.pending().map(\.index)) == [1, 2])
        await env.drive(transport)
        #expect(try await item(coordinator, ready.id).state == .delivered)
    }

    @Test("the regia cancelled the upload meanwhile: the final status is applied, nothing resent")
    func finalStatus() async throws {
        let env = TestEnvironment()
        let (coordinator, transport, ready, uploadID) = try await sending(env)
        _ = try await env.regia.cancelUpload(uploadID: uploadID)
        let me = await env.regia.meCalls
        await transport.fail(uploadID, 1, with: Self.lost)
        await env.settle()
        let now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped && now.stopReason == .cancelledByRegia)
        let seen14 = await env.regia.meCalls
        #expect(seen14 == me)
        let seen15 = await transport.startCalls
        #expect(seen15 == [[0, 1, 2]])
        #expect(env.staging.itemIDsOnDisk().isEmpty)
    }

    @Test("the status says upload_not_found: a new upload (§ 8), so new parts, the old part not resent")
    func uploadLost() async throws {
        let env = TestEnvironment()
        let (coordinator, transport, ready, uploadID) = try await sending(env)
        await env.regia.set(statusErrors: [.api(ContractFixtures.error(.uploadNotFound))])
        await transport.fail(uploadID, 1, with: Self.lost)
        await env.settle()
        let now = try await item(coordinator, ready.id)
        // Part 0's file went when it was confirmed: a new upload needs every
        // part, so the item goes back to «da preparare».
        #expect(now.state == .toPrepare && now.uploadID == nil && now.confirmedParts.isEmpty)
        let starts = await transport.startCalls
        #expect(starts == [[0, 1, 2]], "the lost upload's part never sent again")
        let cancels = await transport.cancelCalls
        #expect(cancels.contains(uploadID), "its other parts taken back")
    }

    @Test("the status says device_revoked: every item stops, pair again")
    func revoked() async throws {
        let env = TestEnvironment()
        let (coordinator, transport, ready, uploadID) = try await sending(env)
        await env.regia.set(statusErrors: [.api(ContractFixtures.error(.deviceRevoked))])
        await transport.fail(uploadID, 1, with: Self.lost)
        await env.settle()
        let now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped && now.stopReason == .pairingLost)
        let seen17 = await transport.startCalls
        #expect(seen17 == [[0, 1, 2]])
    }

    @Test("the regia still out of reach for the status: tried again later, within the same attempts")
    func statusUnreachable() async throws {
        let env = TestEnvironment()
        let (coordinator, transport, ready, uploadID) = try await sending(env)
        await env.regia.set(statusErrors: [.transport(.notConnectedToInternet)])
        await transport.fail(uploadID, 1, with: Self.lost)
        await env.settle()
        #expect(env.scheduler.waits == [env.configuration.retryDelay, env.configuration.retryDelay * 2])
        let seen18 = await transport.startCalls
        #expect(seen18 == [[0, 1, 2], [1]], "sent once the regia answered")
        await env.drive(transport)
        #expect(try await item(coordinator, ready.id).state == .delivered)
    }

    @Test("/me out of reach: tried again later; spent, the item waits «regia non raggiungibile»")
    func meUnreachableThenSpent() async throws {
        let env = TestEnvironment()
        let (coordinator, transport, ready, uploadID) = try await sending(env)
        await env.regia.set(meErrors: [.transport(.timedOut), .transport(.timedOut)])
        await transport.fail(uploadID, 1, with: Self.lost)
        await env.settle()
        // Part 1's attempts are spent; part 2 still travels and goes on.
        #expect(try await item(coordinator, ready.id).state == .sending)
        await transport.deliver(uploadID, 2)
        let now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped && now.stopReason == .regiaUnreachable)
        #expect(now.stopReason?.clearsByItself == true)
        let seen19 = await transport.startCalls
        #expect(seen19 == [[0, 1, 2]])
        #expect(env.staging.existingParts(for: ready.id).contains(1), "the unsent part stays on the phone")
        #expect(
            env.scheduler.waits == [env.configuration.retryDelay, env.configuration.retryDelay * 2],
            "maxPartAttempts counts the checks too: no tight loop")
    }

    @Test("the part started again meanwhile (a status check): not started twice")
    func startedMeanwhile() async throws {
        let env = TestEnvironment()
        let (coordinator, transport, ready, uploadID) = try await sending(env)
        await transport.fail(uploadID, 1, with: Self.lost)
        // A status check runs first (e.g. «refresh»), finds part 1 missing
        // and starts it; then the scheduled resend asks and finds it busy.
        await coordinator.refresh(ready.id)
        await env.settle()
        let starts = await transport.startCalls
        #expect(starts.filter { $0.contains(1) }.count == 2, "first send, then once: \(starts)")
        await env.drive(transport)
        #expect(try await item(coordinator, ready.id).state == .delivered)
    }

    @Test("a burst of network errors (iOS reports them together): one status and one /me for the upload")
    func burstAsksOnce() async throws {
        let env = TestEnvironment()
        let (coordinator, transport, ready, uploadID) = try await sending(env)
        let (status, me) = (await env.regia.statusCalls, await env.regia.meCalls)
        await transport.fail(uploadID, 1, with: Self.lost)
        await transport.fail(uploadID, 2, with: Self.lost)
        await env.settle()
        let statusAsked = await env.regia.statusCalls - status
        let meAsked = await env.regia.meCalls - me
        #expect(statusAsked == 1 && meAsked == 1, "status \(statusAsked), me \(meAsked)")
        let starts = await transport.startCalls
        #expect(starts == [[0, 1, 2], [1, 2]], "both parts again, in one start")
        await env.drive(transport)
        #expect(try await item(coordinator, ready.id).state == .delivered)
    }

    @Test("a burst while the regia is out of reach: one ask per round, not one timeout per part")
    func burstUnreachable() async throws {
        let env = TestEnvironment()
        let (coordinator, transport, ready, uploadID) = try await sending(env)
        let status = await env.regia.statusCalls
        await env.regia.set(statusErrors: [.transport(.timedOut)])
        await transport.fail(uploadID, 1, with: Self.lost)
        await transport.fail(uploadID, 2, with: Self.lost)
        await env.settle()
        let statusAsked = await env.regia.statusCalls - status
        #expect(statusAsked == 2, "one failed ask in the first round, one good ask in the next: \(statusAsked)")
        let starts = await transport.startCalls
        #expect(starts == [[0, 1, 2], [1, 2]])
        await env.drive(transport)
        #expect(try await item(coordinator, ready.id).state == .delivered)
    }

    @Test("a part that arrives while the ask holds the lane is not sent again, and a second copy's failure changes nothing")
    func arrivalDuringTheAsk() async throws {
        let env = TestEnvironment()
        let (coordinator, transport, ready, uploadID) = try await sending(env)
        await transport.fail(uploadID, 1, with: Self.lost)
        let hold = (reached: Gate(), release: Gate())
        await env.regia.set(statusHold: hold)
        let ask = Task { _ = await env.scheduler.runNext() }
        await hold.reached.wait()  // the status (without part 2) is on its way back
        // Part 2 arrives now: its event waits for the lane the ask holds.
        let arrival = Task { await transport.deliver(uploadID, 2) }
        await waitUntil { await coordinator.laneWaiters(ready.id) == 1 }
        hold.release.open()
        await ask.value
        await arrival.value
        let starts = await transport.startCalls
        #expect(starts == [[0, 1, 2], [1]], "part 2 was arriving: only part 1 again")
        var now = try await item(coordinator, ready.id)
        #expect(now.confirmedParts.contains(2))

        // A copy of part 2 that failed late (its file is gone): ignored.
        await transport.inject(
            PartEvent(itemID: ready.id, epoch: now.uploadEpoch, uploadID: uploadID, index: 2,
                      result: .failure(.fileUnreadable)))
        now = try await item(coordinator, ready.id)
        #expect(now.state == .sending && now.uploadID == uploadID, "never prepared again")
        #expect(env.staging.existingParts(for: ready.id).contains(1), "part 1 kept")
        await env.drive(transport)
        #expect(try await item(coordinator, ready.id).state == .delivered)
        #expect(await env.regia.openCalls.count == 1)
    }

    @Test("the ask resends what the regia lacks, but a part waiting out its own 503 delay waits for it")
    func askRespectsBackoff() async throws {
        let env = TestEnvironment()
        let (coordinator, transport, ready, uploadID) = try await sending(env)
        await transport.fail(uploadID, 2, with: Self.lost)
        await transport.fail(uploadID, 1, with: .api(ContractFixtures.error(.serverBusy)))
        #expect(await env.scheduler.runNext())  // the ask for part 2
        var starts = await transport.startCalls
        #expect(starts == [[0, 1, 2], [2]], "part 1 waits for its own delay")
        #expect(await env.scheduler.runNext())  // part 1's own step
        starts = await transport.startCalls
        #expect(starts == [[0, 1, 2], [2], [1]])
        await env.drive(transport)
        #expect(try await item(coordinator, ready.id).state == .delivered)
    }
}
