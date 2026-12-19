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

    @Test("a status check already scheduled does the asking: no second chain next to it")
    func noSecondChain() async throws {
        let env = TestEnvironment()
        let (coordinator, transport, ready, _) = try await sending(env, data: testBytes(count: catchUpFileSize))
        await env.regia.set(verifyingPolls: 3)
        await transport.deliverAll()  // the last part schedules the status check
        let status = await env.regia.statusCalls
        await wake(env, coordinator, within: .seconds(20))
        #expect(try #require(try await coordinator.store.item(ready.id)).state == .delivered)
        #expect(await env.regia.statusCalls == status + 4, "3 × verifying, then delivered: one chain")
    }

    @Test("the only missing part waits out its own delay: the wake waits for it, never asks next to it")
    func waitsForTheBackoff() async throws {
        let env = TestEnvironment()
        let (coordinator, transport, ready, uploadID) = try await sending(env, data: testBytes(count: catchUpFileSize))
        await transport.deliver(uploadID, 0)
        await transport.deliver(uploadID, 2)
        await transport.fail(uploadID, 1, with: .api(ContractFixtures.error(.serverBusy)))
        let status = await env.regia.statusCalls
        await wake(env, coordinator, within: .seconds(20))
        #expect(await env.regia.statusCalls == status, "its step resends it; nothing asked meanwhile")
        #expect(await transport.pending().map(\.index) == [1])
        await env.drive(transport)
        #expect(try #require(try await coordinator.store.item(ready.id)).state == .delivered)
    }

    @Test("each status request of the wake ends by its deadline")
    func requestsBounded() async throws {
        let env = TestEnvironment()
        let (coordinator, transport, _, uploadID) = try await sending(env, data: testBytes(count: catchUpFileSize))
        await transport.deliver(uploadID, 0)
        await transport.dropEverything()
        let before = await env.regia.statusTimeouts.count
        await wake(env, coordinator, within: .seconds(10))
        let asked = Array(await env.regia.statusTimeouts.dropFirst(before))
        #expect(asked == [.seconds(10)], "the first ask gets what is left of the 10 s: \(asked)")
    }

    @Test("the last moments of the wake: no ask with too little time, never a false «non raggiungibile»")
    func lastAskNotCutShort() async throws {
        let env = TestEnvironment()
        let (coordinator, transport, ready, _) = try await sending(env, data: testBytes(count: catchUpFileSize))
        await env.regia.set(verifyingPolls: 10_000)
        await env.regia.set(statusAnswerTakes: .seconds(2))
        await transport.deliverAll()
        await env.settle()  // the status check the last part scheduled runs out of budget
        let before = await env.regia.statusTimeouts.count
        // Asks at 0, 2, 4, 6 s (9, 7, 5, 3 s left); at 8 s only 1 s is left.
        await wake(env, coordinator, within: .seconds(9))
        let asked = Array(await env.regia.statusTimeouts.dropFirst(before)).compactMap { $0 }
        #expect(!asked.isEmpty && asked.allSatisfy { $0 >= TransferCoordinator.catchUpAskFloor }, "\(asked)")
        let item = try #require(try await coordinator.store.item(ready.id))
        #expect(item.state == .sending && item.stopReason == nil)
    }

    @Test("a timeout of the wake's own short bound is «no answer yet»: the item stays as it is")
    func ownBoundTimeoutIsNoAnswer() async throws {
        let env = TestEnvironment()
        let (coordinator, transport, ready, uploadID) = try await sending(env, data: testBytes(count: catchUpFileSize))
        await transport.deliver(uploadID, 0)
        await env.settle()
        await transport.dropEverything()
        await env.regia.set(statusAnswerTakes: .seconds(6))
        let before = await env.regia.statusTimeouts.count
        await wake(env, coordinator, within: .seconds(5))
        #expect(Array(await env.regia.statusTimeouts.dropFirst(before)) == [.seconds(5), .seconds(3)])
        let item = try #require(try await coordinator.store.item(ready.id))
        #expect(item.state == .sending && item.stopReason == nil, "left for the next wake")
    }

    @Test("the first item takes the wake's time: the second is not asked with what is left, nor stopped")
    func secondItemNotCutShort() async throws {
        let env = TestEnvironment()
        let data = testBytes(count: catchUpFileSize)
        let (coordinator, transport) = try await env.launch()
        var items: [TransferItem] = []
        for name in ["a", "b"] {
            let item = try await coordinator.enqueue(env.video(recording: "pk1-recording-\(name)", size: Int64(data.count)))
            let ready = try await coordinator.prepare(item.id, from: MemoryChunkSource(data: data, chunkSize: 700_001))
            try await coordinator.send(ready.id)
            items.append(ready)
        }
        await env.regia.set(verifyingPolls: 10_000)
        await env.regia.set(statusAnswerTakes: .seconds(2))
        await transport.deliverAll()
        await env.settle()  // the status checks the last parts scheduled run out of budget
        let before = await env.regia.statusTimeouts.count
        // The first: asked at 0, 2, 4 s; at 6 s 1 s is left, for it and the second.
        await wake(env, coordinator, within: .seconds(7))
        let asked = Array(await env.regia.statusTimeouts.dropFirst(before)).compactMap { $0 }
        #expect(asked.allSatisfy { $0 >= TransferCoordinator.catchUpAskFloor }, "\(asked)")
        for item in items {
            let now = try #require(try await coordinator.store.item(item.id))
            #expect(now.state == .sending && now.stopReason == nil)
        }
    }

    @Test("a status check running in the item's lane does the asking: the wake never starts a chain next to it")
    func runningStepIsScheduled() async throws {
        let env = TestEnvironment()
        let (coordinator, transport, ready, _) = try await sending(env, data: testBytes(count: catchUpFileSize))
        await env.regia.set(verifyingPolls: 3)
        let hold = (reached: Gate(), release: Gate())
        await env.regia.set(statusHold: hold)
        let before = await env.regia.statusCalls
        await transport.deliverAll()  // schedules the status check
        // It runs and waits for its answer, holding the lane (its mark is gone).
        let held = Task { await env.scheduler.runNext() }
        await hold.reached.wait()
        let done = Gate()
        let run = Task {
            await coordinator.catchUpSending(within: .seconds(30))
            done.open()
        }
        // The wake waits (one pause), it does not ask.
        for _ in 0..<400 where env.scheduler.pendingSteps == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await env.regia.statusCalls == before + 1)
        hold.release.open()
        _ = await held.value
        // Nothing driven yet: a wake asking next to the step would ask now.
        try await Task.sleep(for: .milliseconds(100))
        #expect(await env.regia.statusCalls == before + 1, "the wake did not ask next to the step")
        while !done.isOpen {
            if !(await env.scheduler.runNext()) { try? await Task.sleep(for: .milliseconds(1)) }
        }
        await run.value
        #expect(try #require(try await coordinator.store.item(ready.id)).state == .delivered)
        #expect(await env.regia.statusCalls == before + 4, "3 × verifying, then delivered: one chain")
    }
}

/// The foreground's safety net: an item «in invio» that nothing follows any
/// more (a step lost to a path no rule foresaw) is asked about.
@Suite("Foreground: uploads in flight with nothing following them", .timeLimit(.minutes(1)))
struct FollowIdleSendingTests {
    @Test("nothing travels and nothing is scheduled: a status check, and the missing parts go again")
    func idleItemAsked() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let data = testBytes(count: catchUpFileSize)
        let item = try await coordinator.enqueue(env.video(size: Int64(data.count)))
        let ready = try await coordinator.prepare(item.id, from: MemoryChunkSource(data: data, chunkSize: 700_001))
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        await transport.deliver(uploadID, 0)
        await env.settle()

        // Parts travelling: left alone.
        await coordinator.followIdleSending()
        #expect(env.scheduler.pendingSteps == 0)

        await transport.dropEverything()
        let status = await env.regia.statusCalls
        await coordinator.followIdleSending()
        #expect(env.scheduler.pendingSteps == 1, "one status check, scheduled")
        await coordinator.followIdleSending()
        #expect(env.scheduler.pendingSteps == 1, "never two")
        await env.settle()
        #expect(await env.regia.statusCalls == status + 1)
        #expect(await transport.pending().map(\.index) == [1, 2])
        await env.drive(transport)
        #expect(try #require(try await coordinator.store.item(ready.id)).state == .delivered)
        #expect(await env.regia.assembled(uploadID) == data)
    }
}
