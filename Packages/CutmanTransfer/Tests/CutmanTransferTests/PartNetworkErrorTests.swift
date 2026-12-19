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
        #expect(await env.regia.statusCalls == status + 1)
        #expect(await env.regia.meCalls == me, "the status settled it: no /me")
        #expect(await transport.startCalls == [[0, 1, 2]], "part 1 never sent twice")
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
        #expect(await env.regia.statusCalls == status, "nothing asked before the wait")
        await env.settle()
        #expect(await env.regia.statusCalls == status + 1)
        #expect(await env.regia.meCalls == me + 1)
        #expect(await transport.startCalls == [[0, 1, 2], [1]])
        #expect(env.scheduler.waits == [env.configuration.retryDelay])
        await env.drive(transport)
        #expect(try await item(coordinator, ready.id).state == .delivered)
    }

    @Test("a garbled answer counts as a network error too")
    func invalidResponse() async throws {
        let env = TestEnvironment()
        let (_, transport, _, uploadID) = try await sending(env)
        let status = await env.regia.statusCalls
        await transport.deliverLosingAnswer(uploadID, 1, with: .invalidResponse)
        await env.settle()
        #expect(await env.regia.statusCalls == status + 1)
        #expect(await transport.startCalls == [[0, 1, 2]])
    }

    @Test("an answer that came (408) is not a lost one: no status asked, the part again")
    func answeredRefusal() async throws {
        let env = TestEnvironment()
        let (_, transport, _, uploadID) = try await sending(env)
        let (status, me) = (await env.regia.statusCalls, await env.regia.meCalls)
        await transport.fail(uploadID, 1, with: .api(ContractFixtures.error(.requestTimeout)))
        await env.settle()
        #expect(await env.regia.statusCalls == status)
        #expect(await env.regia.meCalls == me)
        #expect(await transport.startCalls == [[0, 1, 2], [1]])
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
        #expect(await transport.startCalls == [[0, 1, 2]], "no part sent to be refused")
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
        #expect(await env.regia.meCalls == me)
        #expect(await transport.startCalls == [[0, 1, 2]])
        #expect(env.staging.itemIDsOnDisk().isEmpty)
    }

    @Test("the status says upload_not_found: the upload is opened again (§ 8), the old part not resent")
    func uploadLost() async throws {
        let env = TestEnvironment()
        let (_, transport, _, uploadID) = try await sending(env)
        await env.regia.set(statusErrors: [.api(ContractFixtures.error(.uploadNotFound))])
        await transport.fail(uploadID, 1, with: Self.lost)
        await env.settle()
        #expect(await env.regia.openCalls.count == 2, "reopened, as § 8 says")
        #expect(await env.regia.meCalls >= 1)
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
        #expect(await transport.startCalls == [[0, 1, 2]])
    }

    @Test("the regia still out of reach for the status: tried again later, within the same attempts")
    func statusUnreachable() async throws {
        let env = TestEnvironment()
        let (coordinator, transport, ready, uploadID) = try await sending(env)
        await env.regia.set(statusErrors: [.transport(.notConnectedToInternet)])
        await transport.fail(uploadID, 1, with: Self.lost)
        await env.settle()
        #expect(env.scheduler.waits == [env.configuration.retryDelay, env.configuration.retryDelay * 2])
        #expect(await transport.startCalls == [[0, 1, 2], [1]], "sent once the regia answered")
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
        let now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped && now.stopReason == .regiaUnreachable)
        #expect(now.stopReason?.clearsByItself == true)
        #expect(await transport.startCalls == [[0, 1, 2]])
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
}
