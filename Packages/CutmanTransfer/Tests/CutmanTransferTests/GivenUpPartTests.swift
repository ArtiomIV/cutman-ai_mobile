import CutmanProtocol
import Foundation
import Testing

@testable import CutmanTransfer

/// 20 MiB + a bit in 8 MiB parts: three parts, the last one short.
private let givenUpFileSize = Int(20 * mib) + 4321

/// A part out of attempts ends only its own retries; the item waits with
/// its reason once nothing else of the upload travels, whichever way the
/// last of the others ended.
@Suite("A part given up: the item never stays «in invio» with nothing travelling", .timeLimit(.minutes(1)))
struct GivenUpPartTests {
    private func sending(_ env: TestEnvironment) async throws -> (
        TransferCoordinator, FakePartTransport, TransferItem, String
    ) {
        let (coordinator, transport) = try await env.launch()
        let data = testBytes(count: givenUpFileSize)
        let item = try await coordinator.enqueue(env.video(size: Int64(data.count)))
        let ready = try await coordinator.prepare(item.id, from: MemoryChunkSource(data: data, chunkSize: 700_001))
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        return (coordinator, transport, ready, uploadID)
    }

    private func item(_ coordinator: TransferCoordinator, _ id: UUID) async throws -> TransferItem {
        try #require(try await coordinator.store.item(id))
    }

    /// `index` refused `503` until its attempts are spent.
    private func giveUp(_ env: TestEnvironment, _ transport: FakePartTransport, _ uploadID: String, _ index: Int)
        async
    {
        for _ in 0..<env.configuration.maxPartAttempts {
            await transport.fail(uploadID, index, with: .api(ContractFixtures.error(.serverBusy)))
            await env.settle()
        }
    }

    @Test("part 0 given up, part 1's answer lost and its ask finds it in: the item waits «regia non pronta»")
    func lastAnswerLostAfterGivingUp() async throws {
        let env = TestEnvironment()
        let (coordinator, transport, ready, uploadID) = try await sending(env)
        await giveUp(env, transport, uploadID, 0)
        await transport.deliver(uploadID, 2)
        #expect(try await item(coordinator, ready.id).state == .sending, "part 1 still travels")
        await transport.deliverLosingAnswer(uploadID, 1, with: .transport(.networkConnectionLost))
        await env.settle()
        let now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped, "nothing travels and nothing is scheduled: never stuck «in invio»")
        #expect(now.stopReason == .regiaNotReady)
        #expect(now.confirmedParts == [1, 2])
        #expect(env.staging.existingParts(for: ready.id) == [0], "the given-up part stays on the phone")

        try await coordinator.retryWaiting()
        await env.settle()
        await env.drive(transport)
        #expect(try await item(coordinator, ready.id).state == .delivered)
    }

    @Test("a given-up part that the regia gets after all (a sibling's ask resent it) is given up no more")
    func givenUpThenDelivered() async throws {
        let env = TestEnvironment()
        let (coordinator, transport, ready, uploadID) = try await sending(env)
        await giveUp(env, transport, uploadID, 1)
        // Part 2's network error: the ask resends what the regia lacks, part 1 too.
        await transport.fail(uploadID, 2, with: .transport(.networkConnectionLost))
        await env.settle()
        #expect(await transport.pending().map(\.index) == [0, 1, 2])
        await transport.deliver(uploadID, 1)
        await transport.deliver(uploadID, 0)
        #expect(try await item(coordinator, ready.id).state == .sending, "part 2 still travels")
        await env.drive(transport)
        #expect(try await item(coordinator, ready.id).state == .delivered)
    }

    @Test("a sibling's upload_not_found goes first: a new opening, never the given-up part's wait")
    func uploadLostBeforeGivenUp() async throws {
        let env = TestEnvironment()
        let (coordinator, transport, ready, uploadID) = try await sending(env)
        await giveUp(env, transport, uploadID, 1)
        await transport.fail(uploadID, 2, with: .api(ContractFixtures.error(.uploadNotFound)))
        var now = try await item(coordinator, ready.id)
        #expect(now.state == .sending, "not stopped before the step that decides: \(String(describing: now.stopReason))")
        await env.settle()
        now = try await item(coordinator, ready.id)
        #expect(now.stopReason != .regiaNotReady)
        #expect(await env.regia.openCalls.count == 2, "opened again")
        await env.drive(transport)
        #expect(try await item(coordinator, ready.id).state == .delivered)
    }
}
