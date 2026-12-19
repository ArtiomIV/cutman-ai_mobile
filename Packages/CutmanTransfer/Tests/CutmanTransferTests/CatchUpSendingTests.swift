import CutmanProtocol
import Foundation
import Testing

@testable import CutmanTransfer

/// 20 MiB + a bit in 8 MiB parts: three parts, the last one short.
private let catchUpFileSize = Int(20 * mib) + 4321

/// T16.13: a background wake follows the uploads «in invio» that iOS left
/// with nothing travelling (tasks ended or dropped while the app slept).
@Suite("Background wake: uploads in flight followed", .timeLimit(.minutes(1)))
struct CatchUpSendingTests {
    private func sending(_ env: TestEnvironment, data: Data) async throws -> (
        TransferCoordinator, FakePartTransport, TransferItem, String
    ) {
        let (coordinator, transport) = try await env.launch()
        let item = try await coordinator.enqueue(env.video(size: Int64(data.count)))
        let ready = try await coordinator.prepare(item.id, from: MemoryChunkSource(data: data, chunkSize: 700_001))
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        return (coordinator, transport, ready, uploadID)
    }

    /// Runs the wake while letting the scheduler's steps (its pauses) run.
    private func wake(_ env: TestEnvironment, _ coordinator: TransferCoordinator, within limit: Duration) async {
        let done = Gate()
        let run = Task {
            await coordinator.catchUpSending(within: limit)
            done.open()
        }
        while !done.isOpen {
            if !(await env.scheduler.runNext()) { try? await Task.sleep(for: .milliseconds(1)) }
        }
        await run.value
    }

    @Test("iOS dropped the tasks: the wake asks the regia and hands the missing parts over again")
    func droppedTasksResent() async throws {
        let env = TestEnvironment()
        let data = testBytes(count: catchUpFileSize)
        let (coordinator, transport, ready, uploadID) = try await sending(env, data: data)
        await transport.deliver(uploadID, 0)
        await env.settle()
        await transport.dropEverything()
        let status = await env.regia.statusCalls
        await wake(env, coordinator, within: .seconds(20))
        #expect(await env.regia.statusCalls == status + 1)
        #expect(await transport.pending().map(\.index) == [1, 2], "handed over again")
        #expect(try #require(try await coordinator.store.item(ready.id)).state == .sending)
        await env.drive(transport)
        #expect(try #require(try await coordinator.store.item(ready.id)).state == .delivered)
        #expect(await env.regia.assembled(uploadID) == data)
    }

    @Test("every part in, the regia still verifying: the wake returns only once it is «consegnato»")
    func verifyingFollowedToDelivered() async throws {
        let env = TestEnvironment()
        let data = testBytes(count: catchUpFileSize)
        let (coordinator, transport, ready, uploadID) = try await sending(env, data: data)
        await env.regia.set(verifyingPolls: 3)
        await transport.deliverAll()
        await wake(env, coordinator, within: .seconds(20))
        #expect(try #require(try await coordinator.store.item(ready.id)).state == .delivered)
        #expect(await env.regia.assembled(uploadID) == data)
    }

    @Test("a regia verifying for ever: the wake gives up within its time")
    func boundedByTheGrant() async throws {
        let env = TestEnvironment()
        let (coordinator, transport, ready, _) = try await sending(env, data: testBytes(count: catchUpFileSize))
        await env.regia.set(verifyingPolls: 10_000)
        await transport.deliverAll()
        // Returns (the suite's time limit would fail it otherwise) with the
        // item still «in invio»: the next wake or the foreground goes on.
        await wake(env, coordinator, within: .seconds(10))
        #expect(try #require(try await coordinator.store.item(ready.id)).state == .sending)
    }

    @Test("parts still travelling: the wake leaves them to the background session, no status asked")
    func travellingLeftAlone() async throws {
        let env = TestEnvironment()
        let (coordinator, transport, _, _) = try await sending(env, data: testBytes(count: catchUpFileSize))
        let status = await env.regia.statusCalls
        await wake(env, coordinator, within: .seconds(20))
        #expect(await env.regia.statusCalls == status)
        #expect(await transport.startCalls == [[0, 1, 2]])
    }
}
