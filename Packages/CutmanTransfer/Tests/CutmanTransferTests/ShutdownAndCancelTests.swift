import CutmanProtocol
import Foundation
import Testing

@testable import CutmanTransfer

/// 20 MiB + a bit in 8 MiB parts: three parts, the last one short.
private let fileSize = Int(20 * mib) + 4321

@Suite("Shutdown of an old pairing and cancel outcomes", .timeLimit(.minutes(1)))
struct ShutdownAndCancelTests {
    private func prepared(
        _ env: TestEnvironment, _ coordinator: TransferCoordinator, data: Data, recording: String = "pk1-recording-a"
    ) async throws -> TransferItem {
        let item = try await coordinator.enqueue(env.video(recording: recording, size: Int64(data.count)))
        let ready = try await coordinator.prepare(item.id, from: MemoryChunkSource(data: data, chunkSize: 700_001))
        try #require(ready.state == .queued)
        return ready
    }

    private func item(_ coordinator: TransferCoordinator, _ id: UUID) async throws -> TransferItem {
        try #require(try await coordinator.store.item(id))
    }

    @Test("shutdown while a disk-full wait is pending: the wait fires and nothing reaches the old regia")
    func shutdownDuringDiskFullWait() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: fileSize))
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        await transport.deliver(uploadID, 0)
        await env.settle()
        await transport.fail(uploadID, 2, with: .api(ContractFixtures.error(.diskFull)))
        let before = try await item(coordinator, ready.id)
        #expect(before.stopReason == .regiaDiskFull)
        #expect(env.scheduler.waits == [.seconds(30)])
        let opens = await env.regia.openCalls.count
        let polls = await env.regia.statusCalls
        let starts = await transport.startCalls

        await coordinator.shutdown()
        #expect(await coordinator.isShutDownForGood)
        #expect(await transport.invalidated, "the old transport is closed")

        await env.scheduler.runAll()
        await env.settle()
        #expect(await env.regia.openCalls.count == opens, "no reopen to the old regia")
        #expect(await env.regia.statusCalls == polls)
        #expect(await transport.startCalls == starts, "no part sent")
        #expect(try await item(coordinator, ready.id) == before, "the item is left as it was")

        // Every later pass is a no-op too.
        try await coordinator.retryWaiting()
        try await coordinator.runOnce { _ in nil }
        await coordinator.refresh(ready.id)
        #expect(await env.regia.openCalls.count == opens)
        #expect(await env.regia.statusCalls == polls)
        // A late part event of the old runtime changes nothing.
        await coordinator.handle(
            PartEvent(itemID: ready.id, epoch: before.uploadEpoch, uploadID: uploadID, index: 1, result: .failure(.transport(.timedOut))))
        #expect(try await item(coordinator, ready.id) == before)
    }

    @Test("shutdown while POST /uploads is answering: the late answer is not written, no part starts")
    func shutdownDuringOpen() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: fileSize))
        let hold = (reached: Gate(), release: Gate())
        await env.regia.set(openHold: hold)
        let sending = Task { try await coordinator.send(ready.id) }
        await hold.reached.wait()
        await coordinator.shutdown()
        hold.release.open()
        let answer = try await sending.value
        #expect(answer.state == .queued && answer.uploadID == nil, "the item as it was")
        #expect(try await item(coordinator, ready.id) == ready)
        #expect(await transport.startCalls.isEmpty, "no part sent with the old pairing")
        #expect(env.secrets.keys.isEmpty, "no upload token kept from the old regia")
        #expect(env.scheduler.pendingSteps == 0)
    }

    @Test("shutdown while GET /uploads/{id} is answering: the late status is not written")
    func shutdownDuringPoll() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: fileSize))
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        await transport.deliver(uploadID, 0)
        await env.settle()
        let before = try await item(coordinator, ready.id)
        let starts = await transport.startCalls
        let hold = (reached: Gate(), release: Gate())
        await env.regia.set(statusHold: hold)
        await coordinator.refresh(ready.id)
        let poll = Task { _ = await env.scheduler.runNext() }
        await hold.reached.wait()
        await coordinator.shutdown()
        hold.release.open()
        await poll.value
        await env.scheduler.runAll()
        #expect(try await item(coordinator, ready.id) == before)
        #expect(await transport.startCalls == starts)
        #expect(await env.regia.openCalls.count == 1)
    }

    @Test("cancel outcome: an open upload is cancelled on the regia")
    func cancelledOnRegia() async throws {
        let env = TestEnvironment()
        let (coordinator, _) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: fileSize))
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        let outcome = try await coordinator.cancelReporting(ready.id)
        #expect(outcome.regia == .cancelled)
        #expect(outcome.item.state == .cancelled)
        #expect(await env.regia.upload(uploadID)?.status == .cancelled)
    }

    @Test("cancel outcome: a video never opened on the regia has nothing open there")
    func cancelNothingOpen() async throws {
        let env = TestEnvironment()
        let (coordinator, _) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: fileSize))
        let outcome = try await coordinator.cancelReporting(ready.id)
        #expect(outcome.regia == .nothingOpen)
        #expect(outcome.item.state == .cancelled)
        #expect(await env.regia.cancelCalls == 0)
    }

    @Test("cancel outcome: regia unreachable, or the upload in another evening (404): removed here, the regia told later")
    func cancelNotReached() async throws {
        for error in [MobileAPIError.transport(.notConnectedToInternet), .api(ContractFixtures.error(.uploadNotFound))] {
            let env = TestEnvironment()
            let (coordinator, transport) = try await env.launch()
            let ready = try await prepared(env, coordinator, data: testBytes(count: fileSize))
            let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
            await env.regia.set(cancelErrors: [error])
            let outcome = try await coordinator.cancelReporting(ready.id)
            #expect(outcome.regia == .notReached(uploadID: uploadID), "\(error)")
            #expect(outcome.item.state == .cancelled, "removed from the list on the phone")
            #expect(await transport.pending().isEmpty, "nothing left travelling")
            #expect(env.staging.itemIDsOnDisk().isEmpty)
        }
    }

    @Test("cancel on the phone, before the queue started: the parts on their way stop, the regia is not asked")
    func cancelOnPhone() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: fileSize))
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        #expect(await !transport.pending().isEmpty)
        // A new process that iOS's session still holds the parts of; never attached.
        let store = TransferStore(modelContainer: try TransferStore.makeContainer(url: env.storeURL))
        let fresh = env.makeCoordinator(store: store, transport: transport)
        let outcome = try await fresh.cancelOnPhone(ready.id)
        #expect(outcome.regia == .notReached(uploadID: uploadID))
        #expect(outcome.item.state == .cancelled && outcome.item.uploadID == nil)
        #expect(await transport.pending().isEmpty, "nothing left travelling")
        #expect(await env.regia.cancelCalls == 0)
        #expect(env.staging.itemIDsOnDisk().isEmpty && env.secrets.keys.isEmpty)
        #expect(try await fresh.cancelOnPhone(ready.id).regia == .nothingOpen)
    }

    @Test("cancel outcome: already delivered on the regia: kept as delivered, said so")
    func cancelAlreadyDelivered() async throws {
        var env = TestEnvironment()
        env.configuration.maxStatusPolls = 0
        let (coordinator, transport) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: fileSize))
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        await env.drive(transport)
        _ = try await env.regia.uploadStatus(uploadID: uploadID)
        let outcome = try await coordinator.cancelReporting(ready.id)
        #expect(outcome.regia == .alreadyDelivered)
        #expect(outcome.item.state == .delivered)
        // Asking again on a final item says the same, with no request.
        let calls = await env.regia.cancelCalls
        let again = try await coordinator.cancelReporting(ready.id)
        #expect(again.regia == .alreadyDelivered)
        #expect(await env.regia.cancelCalls == calls)
    }
}
