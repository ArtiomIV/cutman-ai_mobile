import CutmanProtocol
import Foundation
import Testing

@testable import CutmanTransfer

/// 20 MiB + a bit in 8 MiB parts: three parts, the last one short.
private let raceFileSize = Int(20 * mib) + 4321

/// Waits (up to `seconds`) for `condition`. Used where the OLD code did
/// something at once that the queue must now do only in its turn: the
/// test gives the old behaviour time to show, then goes on either way.
private func eventually(_ seconds: Double = 1, _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}

/// The races and loops found in the T16.13 reviews, fixed by one lane per
/// item, an epoch per opening and bounded reopenings. Every test failed on
/// the queue of 0dd051b (`nullTokenIsBounded` never ended there).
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
        // The old queue ran the cancel at once, up to its DELETE.
        _ = await eventually { deleting.reached.isOpen }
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
        _ = await eventually { await env.regia.openCalls.count == 2 }
        hold.release.open()
        let cancelled = try await cancelling.value
        await late.value
        await env.settle()

        #expect(cancelled.state == .cancelled)
        #expect(try await item(coordinator, ready.id).state == .cancelled)
        #expect(await transport.pending().isEmpty, "nothing reopened is left travelling")
        #expect(env.secrets.keys.isEmpty)
        if let reopened = await env.regia.upload(recordingID: "pk1-recording-a") {
            #expect(reopened.status == .cancelled, "an upload opened meanwhile is cancelled too")
        }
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
        #expect(opens <= 4, "the first open and at most 3 reopens (\(opens))")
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
        #expect(opens <= 4, "the first open and at most 3 reopens (\(opens))")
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
        // The phone lost the token: the next status check reopens the upload.
        try env.secrets.delete("upload-token." + uploadID)
        let starting = (reached: Gate(), release: Gate())
        await transport.set(inFlightHold: starting)
        let first = Task {
            await coordinator.refresh(ready.id)
            await env.settle()
        }
        await starting.reached.wait()  // reopened; the missing part about to start
        let status = (reached: Gate(), release: Gate())
        await env.regia.set(statusHold: status)
        let second = Task {
            await coordinator.refresh(ready.id)
            await env.settle()
        }
        _ = await eventually { status.reached.isOpen }
        starting.release.open()
        // While that answer is held, ask again and again (the old queue lost
        // its «polling» marker when the reopening poll ended).
        _ = await eventually {
            await coordinator.refresh(ready.id)
            return await env.regia.maxStatusInFlight > 1
        }
        status.release.open()
        await first.value
        await second.value
        await env.drive(transport)

        #expect(await env.regia.maxStatusInFlight == 1)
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

    // MARK: - Passes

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
