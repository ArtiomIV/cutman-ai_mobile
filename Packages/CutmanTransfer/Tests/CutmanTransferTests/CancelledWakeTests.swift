import CutmanProtocol
import Foundation
import Testing

@testable import CutmanTransfer

/// 20 MiB + a bit in 8 MiB parts: three parts, the last one short.
private let fileSize = Int(20 * mib) + 4321

/// iOS ends a wake by cancelling it: what was in the middle stays as it is
/// for the next pass, never a stop the regia did not cause.
@Suite("A cancelled pass leaves the queue as it is", .timeLimit(.minutes(1)))
struct CancelledWakeTests {
    private func prepared(_ env: TestEnvironment, _ coordinator: TransferCoordinator, recording: String) async throws
        -> TransferItem
    {
        let data = testBytes(count: fileSize)
        let item = try await coordinator.enqueue(env.video(recording: recording, size: Int64(data.count)))
        let ready = try await coordinator.prepare(item.id, from: MemoryChunkSource(data: data, chunkSize: 700_001))
        try #require(ready.state == .queued)
        return ready
    }

    private func state(_ coordinator: TransferCoordinator, _ id: UUID) async throws -> (TransferState, StopReason?) {
        let item = try #require(try await coordinator.store.item(id))
        return (item.state, item.stopReason)
    }

    @Test("cancelled while POST /uploads travels: the item stays «in coda», the next is not opened")
    func cancelledDuringOpen() async throws {
        let env = TestEnvironment()
        let (coordinator, _) = try await env.launch()
        let first = try await prepared(env, coordinator, recording: "pk1-recording-a")
        let second = try await prepared(env, coordinator, recording: "pk1-recording-b")
        let hold = (reached: Gate(), release: Gate())
        await env.regia.set(openHold: hold)
        let pass = Task { try await coordinator.runOnce(source: { _ in nil }) }
        await hold.reached.wait()
        pass.cancel()
        hold.release.open()
        try await pass.value
        #expect(try await state(coordinator, first.id) == (.queued, nil))
        #expect(try await state(coordinator, second.id) == (.queued, nil))
        #expect(await env.regia.openCalls.count == 1, "the pass ends at the cancel")
        // The next pass opens both (the regia resumes a half-opened upload).
        try await coordinator.runOnce(source: { _ in nil })
        #expect(try await state(coordinator, first.id).0 == .sending)
        #expect(try await state(coordinator, second.id).0 == .sending)
    }

    @Test("cancelled while GET /me travels: the item stays «in coda», never «regia non raggiungibile»")
    func cancelledDuringMe() async throws {
        let env = TestEnvironment()
        let (coordinator, _) = try await env.launch()
        let ready = try await prepared(env, coordinator, recording: "pk1-recording-a")
        let hold = (reached: Gate(), release: Gate())
        await env.regia.set(meHold: hold)
        let pass = Task { try await coordinator.runOnce(source: { _ in nil }) }
        await hold.reached.wait()
        pass.cancel()
        hold.release.open()
        try await pass.value
        #expect(try await state(coordinator, ready.id) == (.queued, nil))
        #expect(await env.regia.openCalls.isEmpty)
    }

    @Test("a wake's catch-up cancelled while GET /me travels after upload_not_found: the item stays «in invio»")
    func cancelledDuringUploadLost() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let data = testBytes(count: fileSize)
        let item = try await coordinator.enqueue(env.video(recording: "pk1-recording-a", size: Int64(data.count)))
        let ready = try await coordinator.prepare(item.id, from: MemoryChunkSource(data: data, chunkSize: 700_001))
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        // iOS dropped the tasks while the app slept: the wake asks the status.
        await transport.dropEverything()
        await env.regia.set(statusErrors: [.api(ContractFixtures.error(.uploadNotFound))])
        let hold = (reached: Gate(), release: Gate())
        await env.regia.set(meHold: hold)
        let status = await env.regia.statusCalls
        let wake = Task { await coordinator.catchUpSending(within: .seconds(20)) }
        await hold.reached.wait()
        wake.cancel()
        hold.release.open()
        await wake.value
        let after = try #require(try await coordinator.store.item(ready.id))
        #expect(after.state == .sending && after.stopReason == nil, "never «regia non raggiungibile»")
        #expect(after.uploadID == uploadID)
        #expect(await env.regia.statusCalls == status + 1)
        #expect(await env.regia.openCalls.count == 1, "no new upload opened")
        // The next wake asks again: the regia knows the upload, the parts go again.
        await coordinator.catchUpSending(within: .seconds(20))
        #expect(await env.regia.statusCalls == status + 2)
        #expect(await transport.pending().map(\.index) == [0, 1, 2], "handed over again")
        await env.drive(transport)
        #expect(try #require(try await coordinator.store.item(ready.id)).state == .delivered)
        #expect(await env.regia.assembled(uploadID) == data)
    }

    @Test("retryWaiting cancelled while it sends again: the item stays «in coda», not stopped again")
    func cancelledDuringRetry() async throws {
        let env = TestEnvironment()
        let (coordinator, _) = try await env.launch()
        let ready = try await prepared(env, coordinator, recording: "pk1-recording-a")
        await env.regia.set(openErrors: [.transport(.cannotConnectToHost)])
        try await coordinator.send(ready.id)
        #expect(try await state(coordinator, ready.id) == (.stopped, .regiaUnreachable))
        let hold = (reached: Gate(), release: Gate())
        await env.regia.set(openHold: hold)
        let retry = Task { try await coordinator.retryWaiting() }
        await hold.reached.wait()
        retry.cancel()
        hold.release.open()
        try await retry.value
        #expect(try await state(coordinator, ready.id) == (.queued, nil))
    }
}
