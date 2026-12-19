import CutmanProtocol
import Foundation
import Testing

@testable import CutmanTransfer

/// 20 MiB + a bit in 8 MiB parts: three parts, the last one short.
private let raceFileSize = Int(20 * mib) + 4321

/// The races and loops found in the T16.13 reviews, fixed by one lane per
/// item, an epoch per opening and bounded reopenings. The first thirteen
/// failed on the queue of 0dd051b (`nullTokenIsBounded` never ended there);
/// the reopen timing, `upload_closed` and stale-pass tests came with 89fac36's
/// review. No fixed sleeps: they wait on gates, on the manual scheduler, and
/// (`waitUntil`, polling every millisecond under the suite's time limit) on
/// the coordinator's lane and cancel counters.
@Suite("Queue: races and bounded loops", .timeLimit(.minutes(1)))
struct TransferRaceTests {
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

    // MARK: - Lookups and cancels

    @Test("a cancelled item holding the same upload id never hides the events of the live one")
    func cancelledRowDoesNotHideEvents() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let data = testBytes(count: raceFileSize)
        let first = try await prepared(env, coordinator, data: data)
        let uploadID = try #require(try await coordinator.send(first.id).uploadID)
        // The DELETE never reaches the regia: its upload stays open there.
        await env.regia.set(cancelErrors: [.transport(.notConnectedToInternet)])
        _ = try await coordinator.cancel(first.id)

        // The same recording queued again: the regia resumes the same upload.
        let again = try await prepared(env, coordinator, data: data)
        #expect(again.id != first.id)
        #expect(try await coordinator.send(again.id).uploadID == uploadID)
        await env.drive(transport)
        #expect(try await item(coordinator, again.id).state == .delivered)
        #expect(await env.regia.assembled(uploadID) == data)
    }

    @Test("cancel while the opened upload's parts are being started: no part of it left travelling, DELETE sent")
    func cancelWhileStartingParts() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: raceFileSize))
        let starting = (reached: Gate(), release: Gate())
        await transport.set(inFlightHold: starting)
        let deleting = (reached: Gate(), release: Gate())
        await env.regia.set(cancelHold: deleting)
        let sending = Task { try await coordinator.send(ready.id) }
        await starting.reached.wait()  // opened; its parts about to start
        let cancelling = Task { try await coordinator.cancel(ready.id) }
        await waitUntil { await coordinator.cancelsWaitingCount(ready.id) == 1 }
        // The old queue ran the cancel at once, up to its DELETE.
        #expect(!deleting.reached.isOpen, "the cancel waits for the opening in its lane")
        starting.release.open()
        _ = try? await sending.value
        deleting.release.open()
        let cancelled = try await cancelling.value
        await env.settle()

        #expect(cancelled.state == .cancelled)
        #expect(await transport.pending().isEmpty, "nothing of the cancelled upload still travels")
        #expect(env.secrets.keys.isEmpty)
        let upload = try #require(await env.regia.upload(recordingID: "pk1-recording-a"))
        #expect(upload.status == .cancelled, "the regia's upload is cancelled too")
    }

    @Test("a new upload opened while the cancel's DELETE travels: the cancel wins, nothing of it left")
    func reopenRacingCancel() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: raceFileSize))
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        let first = try #require(await transport.pending().first)
        await env.regia.drop(uploadID)  // the regia lost it: the next answer about it is 404
        let hold = (reached: Gate(), release: Gate())
        await env.regia.set(cancelHold: hold)
        let cancelling = Task { try await coordinator.cancel(ready.id) }
        await hold.reached.wait()  // the DELETE is on its way
        // A part's answer of just before (already on its way to the queue):
        // the upload is gone. The old queue opened a new one at once.
        let late = Task {
            await transport.inject(partEvent(first, .failure(.api(ContractFixtures.error(.uploadNotFound)))))
        }
        await waitUntil { await coordinator.laneWaiters(ready.id) == 1 }  // the event waits behind the cancel
        #expect(await env.regia.openCalls.count == 1, "nothing reopened while the cancel runs")
        hold.release.open()
        let cancelled = try await cancelling.value
        await late.value
        await env.settle()

        #expect(cancelled.state == .cancelled)
        #expect(try await item(coordinator, ready.id).state == .cancelled)
        #expect(await transport.pending().isEmpty, "nothing reopened is left travelling")
        #expect(env.secrets.keys.isEmpty)
        #expect(await env.regia.openCalls.count == 1, "the late event, after the cancel, reopened nothing")
        #expect(await env.regia.upload(recordingID: "pk1-recording-a") == nil, "no upload opened meanwhile")
    }

    @Test("a reopening that gets another upload id deletes the old upload's token at once")
    func reopenWithAnotherIDDeletesTheOldToken() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: raceFileSize))
        let old = try #require(try await coordinator.send(ready.id).uploadID)
        #expect(env.secrets.keys == ["upload-token." + old])
        await transport.dropEverything()
        _ = try await coordinator.store.update(ready.id, event: .stop(.regiaUnreachable))
        // Meanwhile the regia's operator cancelled it: the reopening gets a new upload.
        await env.regia.cancelFromRegia(old)
        try await coordinator.retryWaiting()
        await env.settle()
        let now = try await item(coordinator, ready.id)
        let new = try #require(now.uploadID)
        #expect(new != old)
        #expect(env.secrets.keys == ["upload-token." + new], "only the token of the upload the item holds")
    }

    // MARK: - Bounded loops

    @Test("every part refused for its token, again and again: a few reopens, then a wait that clears")
    func tokenInvalidWaveIsBounded() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: raceFileSize))
        _ = try await coordinator.send(ready.id)
        await env.regia.set(refuseAllTokens: true)
        await env.drive(transport)
        let opens = await env.regia.openCalls.count
        #expect((2...4).contains(opens), "the first open and 1 to 3 reopens (\(opens))")
        let now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped && now.stopReason?.clearsByItself == true)
    }

    @Test("the regia loses every upload as soon as a part arrives: a few reopens, then a wait that clears")
    func lostUploadWaveIsBounded() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: raceFileSize))
        _ = try await coordinator.send(ready.id)
        await env.regia.set(loseUploadOnEveryPart: true)
        await env.drive(transport)
        let opens = await env.regia.openCalls.count
        #expect((2...4).contains(opens), "the first open and 1 to 3 reopens (\(opens))")
        let now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped && now.stopReason?.clearsByItself == true)
    }

    @Test("the Keychain refuses the upload token: the item waits (no part sent without a saved token)")
    func tokenSaveFailureStops() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: raceFileSize))
        env.keychain.failWrites = true
        let now = try await coordinator.send(ready.id)
        await env.settle()
        #expect(now.state == .stopped && now.stopReason?.clearsByItself == true)
        #expect(await transport.startCalls.isEmpty)
        #expect(await env.regia.openCalls.count == 1)

        env.keychain.failWrites = false
        try await coordinator.retryWaiting()
        await env.drive(transport)
        #expect(try await item(coordinator, ready.id).state == .delivered)
    }

    @Test("an open upload answered without a token: one open, then a wait that clears (no poll/retry cycle)")
    func nullTokenIsBounded() async throws {
        let env = TestEnvironment()
        let (coordinator, _) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: raceFileSize))
        await env.regia.set(nullTokenOnOpen: true)
        _ = try await coordinator.send(ready.id)
        await env.settle()
        #expect(await env.regia.openCalls.count == 1)
        let now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped && now.stopReason?.clearsByItself == true)
    }

    @Test("a reopen of the same upload does not give a failing part new attempts")
    func attemptsSurviveAReopen() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: raceFileSize))
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        let checksum = PartFailure.api(ContractFixtures.error(.checksumMismatch))
        await transport.fail(uploadID, 1, with: checksum)
        await env.settle()
        await transport.fail(uploadID, 1, with: checksum)
        await env.settle()
        // Part 1 has been sent 3 times; a stale token makes the queue reopen.
        await transport.fail(uploadID, 1, with: .api(ContractFixtures.error(.tokenInvalid)))
        await env.settle()
        #expect(try await item(coordinator, ready.id).uploadID == uploadID, "the same upload, reopened")
        await transport.fail(uploadID, 1, with: checksum)
        await env.settle()
        let now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped && now.stopReason == .uploadFailed, "attempts counted across the reopen")
    }

    // MARK: - Revocation

    @Test("revoked, seen at GET /me: every item stops, every upload token is deleted")
    func revocationSeenAtMe() async throws {
        let env = TestEnvironment()
        let data = testBytes(count: raceFileSize)
        let a: TransferItem
        let b: TransferItem
        do {
            let (coordinator, _) = try await env.launch()
            a = try await prepared(env, coordinator, data: data)
            _ = try await coordinator.send(a.id)
            b = try await prepared(env, coordinator, data: testBytes(count: 9_000_000, seed: 4), recording: "pk1-b")
        }
        #expect(env.secrets.keys.count == 1)
        let (coordinator, _) = try await env.launch()  // no evening cached: /me is asked
        await env.regia.set(meError: .api(ContractFixtures.error(.deviceRevoked)))
        _ = try? await coordinator.send(b.id)
        await env.settle()
        #expect(try await item(coordinator, b.id).stopReason == .pairingLost)
        #expect(try await item(coordinator, a.id).stopReason == .pairingLost)
        #expect(env.secrets.keys.isEmpty)
    }

    @Test("revoked, seen at POST /uploads: every item stops, every upload token is deleted")
    func revocationSeenAtOpen() async throws {
        let env = TestEnvironment()
        let (coordinator, _) = try await env.launch()
        let a = try await prepared(env, coordinator, data: testBytes(count: raceFileSize))
        _ = try await coordinator.send(a.id)
        let b = try await prepared(env, coordinator, data: testBytes(count: 9_000_000, seed: 4), recording: "pk1-b")
        let waiting = try await prepared(env, coordinator, data: testBytes(count: 9_000_000, seed: 5), recording: "pk1-c")
        _ = try await coordinator.store.update(waiting.id, event: .stop(.regiaUnreachable))
        let later = try await coordinator.enqueue(env.video(recording: "pk1-d"))
        await env.regia.set(openErrors: [.api(ContractFixtures.error(.deviceRevoked))])
        _ = try? await coordinator.send(b.id)
        await env.settle()
        #expect(try await item(coordinator, b.id).stopReason == .pairingLost)
        #expect(try await item(coordinator, a.id).stopReason == .pairingLost)
        #expect(try await item(coordinator, waiting.id).stopReason == .pairingLost, "a wait no longer clears by itself")
        #expect(try await item(coordinator, later.id).stopReason == .pairingLost)
        #expect(env.secrets.keys.isEmpty)
    }

    // MARK: - Pollers and stale events

    @Test("one status poller per item: never two GET /uploads/{id} at once")
    func onePollerPerItem() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let data = testBytes(count: raceFileSize)
        let ready = try await prepared(env, coordinator, data: data)
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        await transport.deliver(uploadID, 0)
        await transport.deliver(uploadID, 1)
        await env.settle()
        // The phone lost the token: the status check below reopens the upload.
        try env.secrets.delete("upload-token." + uploadID)
        let status = (reached: Gate(), release: Gate())
        await env.regia.set(statusHold: status)
        await coordinator.refresh(ready.id)
        #expect(env.scheduler.pendingSteps == 1)
        let first = Task { _ = await env.scheduler.runNext() }
        await status.reached.wait()  // its GET is held
        // Asked again and again meanwhile: one more check at most, waiting.
        for _ in 0..<5 {
            await coordinator.refresh(ready.id)
        }
        #expect(env.scheduler.pendingSteps == 1, "one check pending, not one per ask")
        let second = Task { _ = await env.scheduler.runNext() }
        await waitUntil { await coordinator.laneWaiters(ready.id) == 1 }  // it waits for the lane
        #expect(await env.regia.statusCalls == 1)
        status.release.open()
        await first.value
        await second.value
        await env.drive(transport)

        #expect(await env.regia.maxStatusInFlight == 1)
        #expect(await env.regia.openCalls.count == 2, "reopened once for the lost token")
        #expect(try await item(coordinator, ready.id).state == .delivered)
        #expect(await env.regia.assembled(uploadID) == data)
    }

    @Test("a late event of the same upload id from before a reopen is ignored")
    func staleEventAfterReopenOfTheSameUpload() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let data = testBytes(count: raceFileSize)
        let ready = try await prepared(env, coordinator, data: data)
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        let old = try #require(await transport.pending().first { $0.index == 2 })
        // The phone loses the token: the next status check reopens the same upload.
        try env.secrets.delete("upload-token." + uploadID)
        await coordinator.refresh(ready.id)
        await env.settle()
        #expect(await env.regia.openCalls.count == 2)
        #expect(try await item(coordinator, ready.id).uploadID == uploadID)

        // A completion of before the reopen claims part 2 arrived; the regia never got it.
        let claimed = PartReceived(uploadID: uploadID, part: 2, status: .receiving, receivedCount: 1, partCount: 3)
        await transport.inject(partEvent(old, .success(claimed)))
        await env.settle()
        let now = try await item(coordinator, ready.id)
        #expect(!now.confirmedParts.contains(2))
        #expect(env.staging.existingParts(for: ready.id).contains(2), "its file is kept")
        await env.drive(transport)
        #expect(try await item(coordinator, ready.id).state == .delivered)
        #expect(await env.regia.assembled(uploadID) == data)
    }

    // MARK: - Reopen timing, closed uploads, passes on stale lists

    @Test("an item put back «in coda» by a reopening waits for its scheduled time: no pass opens it earlier")
    func reopenDelayHonouredByPasses() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: raceFileSize))
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        await transport.fail(uploadID, 0, with: .api(ContractFixtures.error(.tokenInvalid)))
        #expect(try await item(coordinator, ready.id).state == .queued)
        #expect(env.scheduler.pendingSteps == 1, "its opening is scheduled")
        try await coordinator.runOnce(source: { _ in nil })
        #expect(try await coordinator.send(ready.id).state == .queued)
        try await coordinator.retryWaiting()
        #expect(await env.regia.openCalls.count == 1, "nobody opened it before its time")
        await env.settle()
        #expect(env.scheduler.waits == [env.configuration.retryDelay])
        #expect(await env.regia.openCalls.count == 2, "its scheduled step opened it")
        #expect(try await item(coordinator, ready.id).state == .sending)
        await env.drive(transport)
        #expect(try await item(coordinator, ready.id).state == .delivered)
    }

    @Test("a lost upload found by a status check: reopened by its scheduled step, no pass opens it earlier")
    func lostAtStatusCheckWaitsForItsTime() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let data = testBytes(count: raceFileSize)
        let ready = try await prepared(env, coordinator, data: data)
        let lost = try #require(try await coordinator.send(ready.id).uploadID)
        await transport.dropEverything()
        await env.regia.drop(lost)  // the next GET /uploads/{id} answers upload_not_found
        await coordinator.refresh(ready.id)
        #expect(await env.scheduler.runNext())
        let now = try await item(coordinator, ready.id)
        #expect(now.state == .queued && now.uploadID == nil)
        #expect(env.scheduler.pendingSteps == 1, "its opening is scheduled")
        try await coordinator.runOnce(source: { _ in nil })
        #expect(try await coordinator.send(ready.id).state == .queued)
        try await coordinator.retryWaiting()
        #expect(await env.regia.openCalls.count == 1, "nobody opened it before its time")
        await env.settle()
        #expect(env.scheduler.waits == [env.configuration.retryDelay])
        #expect(await env.regia.openCalls.count == 2, "its scheduled step opened it")
        let reopened = try #require(try await item(coordinator, ready.id).uploadID)
        #expect(reopened != lost)
        await env.drive(transport)
        #expect(try await item(coordinator, ready.id).state == .delivered)
        #expect(await env.regia.assembled(reopened) == data)
    }

    @Test("parts answered upload_closed while the status says receiving, again and again: a wait, not a loop")
    func uploadClosedContradictionIsBounded() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: raceFileSize))
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        let closed = PartFailure.api(ContractFixtures.error(.uploadClosed))
        for _ in 0..<2 {
            await transport.fail(uploadID, 0, with: closed)
            await env.settle()
        }
        // A part confirmed: the count starts again.
        await transport.deliver(uploadID, 1)
        await env.settle()
        let cap = env.configuration.maxClosedRechecks
        for _ in 0..<cap {
            await transport.fail(uploadID, 0, with: closed)
            await env.settle()
            #expect(try await item(coordinator, ready.id).state == .sending)
        }
        await transport.fail(uploadID, 0, with: closed)
        await env.settle()
        let now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped && now.stopReason == .regiaNotReady)
        #expect(now.stopReason?.clearsByItself == true)
        #expect(await transport.pending().isEmpty, "nothing left travelling")
        #expect(await transport.startCalls.count == 1 + 2 + cap, "part 0 restarted once per status check")
    }

    @Test("a pass never stops an item that moved on after the pass listed it")
    func passDecidesOnTheItemAsItIsNow() async throws {
        var env = TestEnvironment()
        env.configuration.maxItemsWithParts = 3
        let (coordinator, _) = try await env.launch()
        let gated = GatedChunkSource(data: testBytes(count: 9_000_000, seed: 1))
        let a = try await coordinator.enqueue(env.video(recording: "pk1-a", size: 9_000_000))
        let b = try await coordinator.enqueue(env.video(recording: "pk1-b", size: 9_000_001))
        let source: @Sendable (TransferItem) -> (any ChunkSource)? = { item in
            item.recordingID == "pk1-a" ? gated : nil  // b: not readable by this pass
        }
        let pass = Task { try await coordinator.runOnce(source: source) }
        await gated.reached.wait()  // the pass listed a and b; a is being prepared
        // Meanwhile b is prepared by another caller.
        let readyB = try await coordinator.prepare(
            b.id, from: MemoryChunkSource(data: testBytes(count: 9_000_001, seed: 2)))
        #expect(readyB.state == .queued)
        gated.release.open()
        try await pass.value
        await env.settle()
        #expect(try await item(coordinator, a.id).state == .sending)
        let nowB = try await item(coordinator, b.id)
        #expect(nowB.state == .sending, "b was queued when the pass reached it: sent, not stopped as unreadable")
    }

    // MARK: - Passes

    @Test("waitForPass: returns at once with no pass, else when the running pass ends")
    func waitForPass() async throws {
        let env = TestEnvironment()
        let (coordinator, _) = try await env.launch()
        await coordinator.waitForPass()
        let gated = GatedChunkSource(data: testBytes(count: 9_000_000, seed: 3))
        _ = try await coordinator.enqueue(env.video(recording: "pk1-w", size: 9_000_000))
        let pass = Task { try await coordinator.runOnce(source: { _ in gated }) }
        await gated.reached.wait()
        let ended = Flag()
        let waiter = Task {
            await coordinator.waitForPass()
            await ended.set()
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(await ended.value == false, "the pass is still running")
        gated.release.open()
        try await pass.value
        await waiter.value
        #expect(await ended.value)
    }

    @Test("two passes at once never prepare more than maxItemsWithParts videos")
    func concurrentPassesRespectTheLimit() async throws {
        let env = TestEnvironment()
        let (coordinator, _) = try await env.launch()
        let gated = GatedChunkSource(data: testBytes(count: 9_000_000, seed: 1))
        for (n, recording) in ["pk1-a", "pk1-b", "pk1-c"].enumerated() {
            _ = try await coordinator.enqueue(env.video(recording: recording, size: Int64(9_000_000 + n)))
        }
        let source: @Sendable (TransferItem) -> (any ChunkSource)? = { item in
            item.recordingID == "pk1-a"
                ? gated : MemoryChunkSource(data: testBytes(count: 9_000_000, seed: UInt64(item.recordingID.count)))
        }
        let firstPass = Task { try await coordinator.runOnce(source: source) }
        await gated.reached.wait()
        try await coordinator.runOnce(source: source)
        gated.release.open()
        try await firstPass.value
        await env.settle()
        let withParts = try await coordinator.store.items(in: [.preparing, .queued, .sending])
        #expect(withParts.count <= env.configuration.maxItemsWithParts, "\(withParts.count) items hold parts")
    }
}

/// A yes/no a test task sets.
private actor Flag {
    private(set) var value = false

    func set() { value = true }
}
