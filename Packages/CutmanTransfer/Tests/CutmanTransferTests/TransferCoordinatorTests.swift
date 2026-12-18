import CutmanProtocol
import Foundation
import Testing

@testable import CutmanTransfer

/// 20 MiB + a bit in 8 MiB parts: three parts, the last one short.
private let fileSize = Int(20 * mib) + 4321

@Suite("Queue against a fake regia")
struct TransferCoordinatorTests {
    // MARK: - Helpers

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

    // MARK: - Happy path

    @Test("happy path: prepare, open, ALL parts at once, delivered only when the regia says so")
    func happyPath() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let data = testBytes(count: fileSize)
        let ready = try await prepared(env, coordinator, data: data)
        #expect(ready.sha256 == sha256Hex(data))
        #expect(ready.size == Int64(fileSize))
        #expect(ready.partHashes.count == 3)
        #expect(env.staging.existingParts(for: ready.id) == [0, 1, 2])

        let sending = try await coordinator.send(ready.id)
        #expect(sending.state == .sending)
        let uploadID = try #require(sending.uploadID)
        // One start with every part: iOS delays tasks started one by one.
        #expect(await transport.startCalls == [[0, 1, 2]])
        // The upload token is in the secret store, never in SwiftData.
        #expect(env.secrets.keys == ["upload-token." + uploadID])
        let request = try #require(await env.regia.openCalls.first)
        #expect(request.eventID == "evt_1")
        #expect(request.recordingID == "pk1-recording-a")
        #expect(request.partSize == 8 * mib && request.partCount == 3)
        #expect(request.sha256 == sha256Hex(data))

        await transport.deliver(uploadID, 1)
        var now = try await item(coordinator, ready.id)
        #expect(now.confirmedParts == [1])
        #expect(env.staging.existingParts(for: ready.id) == [0, 2], "a confirmed part's file is deleted at once")
        #expect(now.state == .sending)

        await transport.deliver(uploadID, 0)
        await transport.deliver(uploadID, 2)
        now = try await item(coordinator, ready.id)
        #expect(now.state == .delivered)
        #expect(now.deliveredAt != nil)
        #expect(!now.alreadyReceived)
        #expect(await env.regia.assembled(uploadID) == data)
        #expect(await env.regia.upload(uploadID)?.status == .delivered)
        #expect(!FileManager.default.fileExists(atPath: env.staging.directory(for: ready.id).path))
        #expect(env.secrets.keys.isEmpty)
    }

    @Test("all parts in but the regia still verifying: never «consegnato» before `delivered`")
    func neverDeliveredBeforeTheRegiaSaysSo() async throws {
        var env = TestEnvironment()
        env.configuration.maxStatusPolls = 3
        let (coordinator, transport) = try await env.launch()
        await env.regia.set(verifyingPolls: 5)
        let ready = try await prepared(env, coordinator, data: testBytes(count: fileSize))
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        await transport.deliverAll()

        var now = try await item(coordinator, ready.id)
        #expect(now.state == .sending, "3 polls, all `verifying`: still in invio")
        #expect(now.missingParts.isEmpty)
        #expect(await env.sleeper.waits.count == 3)

        await coordinator.refresh(ready.id)
        now = try await item(coordinator, ready.id)
        #expect(now.state == .delivered, "the regia said delivered on a later poll")
        #expect(await env.regia.upload(uploadID)?.status == .delivered)
    }

    // MARK: - Resume

    @Test("resume after a stop: the reopened upload sends only the parts the regia lacks")
    func resumeWithSomePartsReceived() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let data = testBytes(count: fileSize)
        let ready = try await prepared(env, coordinator, data: data)
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        await transport.deliver(uploadID, 0)
        await transport.deliver(uploadID, 2)
        // The Wi-Fi drops: part 1 keeps failing until the item stops.
        for _ in 0..<env.configuration.maxPartAttempts {
            await transport.fail(uploadID, 1, with: .transport(.notConnectedToInternet))
        }
        var now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped)
        #expect(now.stopReason == .regiaUnreachable)
        #expect(now.stopReason?.clearsByItself == true)
        #expect(env.staging.existingParts(for: ready.id) == [1], "the unsent part stays on the phone")

        try await coordinator.retryWaiting()
        now = try await item(coordinator, ready.id)
        #expect(now.state == .sending)
        #expect(now.uploadID == uploadID, "same recording: the regia resumed the same upload")
        #expect(await env.regia.openCalls.count == 2)
        #expect(await transport.pending().map(\.index) == [1])

        await transport.deliverAll()
        #expect(try await item(coordinator, ready.id).state == .delivered)
        #expect(await env.regia.assembled(uploadID) == data)
    }

    @Test("crash mid-upload: after the relaunch only the missing parts are sent again")
    func crashAndRelaunchMidUpload() async throws {
        let env = TestEnvironment()
        let data = testBytes(count: fileSize)
        let id: UUID
        let uploadID: String
        do {
            let (coordinator, transport) = try await env.launch()
            let ready = try await prepared(env, coordinator, data: data)
            id = ready.id
            uploadID = try #require(try await coordinator.send(ready.id).uploadID)
            await transport.deliver(uploadID, 1)
            // Forced quit: iOS cancels every task, the process dies.
            await transport.dropEverything()
        }
        let (coordinator, transport) = try await env.launch()
        #expect(try await item(coordinator, id).state == .sending)
        try await coordinator.resumeAfterLaunch()
        #expect(await transport.startCalls == [[0, 2]])
        await transport.deliverAll()
        let now = try await item(coordinator, id)
        #expect(now.state == .delivered)
        #expect(await env.regia.assembled(uploadID) == data)
    }

    @Test("crash after the regia got a part but before the phone saved it: the regia's list wins")
    func relaunchTrustsTheRegia() async throws {
        let env = TestEnvironment()
        let data = testBytes(count: fileSize)
        let (first, firstTransport) = try await env.launch()
        let ready = try await prepared(env, first, data: data)
        let uploadID = try #require(try await first.send(ready.id).uploadID)
        // The regia stores part 2, the answer never reaches the phone.
        let part = try #require(await firstTransport.pending().first { $0.index == 2 })
        let body = try Data(contentsOf: part.fileURL)
        let opened = try #require(await env.regia.upload(uploadID))
        _ = await env.regia.receivePart(
            uploadID: uploadID, index: 2, token: try #require(opened.tokens.first), body: body, sha256: part.sha256)

        let (coordinator, transport) = try await env.launch()
        try await coordinator.resumeAfterLaunch()
        #expect(await transport.startCalls == [[0, 1]])
        #expect(try await item(coordinator, ready.id).confirmedParts == [2])
        #expect(env.staging.existingParts(for: ready.id) == [0, 1])
    }

    @Test("crash mid-preparation: the relaunch throws the partial parts away and starts again")
    func crashMidPreparation() async throws {
        let env = TestEnvironment()
        let id: UUID
        do {
            let (coordinator, _) = try await env.launch()
            let item = try await coordinator.enqueue(env.video())
            id = item.id
            try await coordinator.store.update(id, event: .startPreparation)
            let writer = try PartWriter(directory: env.staging.directory(for: id), partSize: 8 * mib)
            try writer.append(testBytes(count: Int(9 * mib)))
            // ...the process dies here.
        }
        #expect(!env.staging.existingParts(for: id).isEmpty)
        let (coordinator, _) = try await env.launch()
        try await coordinator.resumeAfterLaunch()
        let now = try await item(coordinator, id)
        #expect(now.state == .toPrepare)
        #expect(!FileManager.default.fileExists(atPath: env.staging.directory(for: id).path))
        let data = testBytes(count: fileSize)
        let ready = try await coordinator.prepare(id, from: MemoryChunkSource(data: data))
        #expect(ready.state == .queued && ready.sha256 == sha256Hex(data))
    }

    @Test("relaunch removes part folders that belong to no live item")
    func leftoverFoldersRemoved() async throws {
        let env = TestEnvironment()
        let (coordinator, _) = try await env.launch()
        let orphan = UUID()
        try FileManager.default.createDirectory(at: env.staging.directory(for: orphan), withIntermediateDirectories: true)
        try await coordinator.resumeAfterLaunch()
        #expect(env.staging.itemIDsOnDisk().isEmpty)
    }

    @Test("a part file lost after the relaunch: the item is prepared again, never sent incomplete")
    func lostPartFile() async throws {
        let env = TestEnvironment()
        let (first, firstTransport) = try await env.launch()
        let ready = try await prepared(env, first, data: testBytes(count: fileSize))
        _ = try await first.send(ready.id)
        await firstTransport.dropEverything()
        env.staging.removePart(for: ready.id, index: 1)

        let (coordinator, transport) = try await env.launch()
        try await coordinator.resumeAfterLaunch()
        #expect(try await item(coordinator, ready.id).state == .toPrepare)
        #expect(await transport.startCalls.isEmpty)
    }

    // MARK: - Duplicates and resumes with other sizes

    @Test("a recording the regia already has: «già ricevuto», nothing sent")
    func alreadyDelivered() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let data = testBytes(count: fileSize)
        await env.regia.seed(
            FakeRegia.Upload(
                id: await env.regia.makeID(), recordingID: "pk1-recording-a", size: Int64(data.count),
                sha256: sha256Hex(data), partSize: 8 * mib, partCount: 3, status: .delivered))
        let ready = try await prepared(env, coordinator, data: data)
        let done = try await coordinator.send(ready.id)
        #expect(done.state == .delivered)
        #expect(done.alreadyReceived)
        #expect(await transport.startCalls.isEmpty)
        #expect(env.secrets.keys.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: env.staging.directory(for: ready.id).path))
    }

    @Test("a resumed upload with another part size: the parts are written again with the regia's size")
    func resumedWithAnotherPartSize() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let data = testBytes(count: fileSize)
        let existing = await env.regia.makeID()
        await env.regia.seed(
            FakeRegia.Upload(
                id: existing, recordingID: "pk1-recording-a", size: Int64(data.count), sha256: sha256Hex(data),
                partSize: 16 * mib, partCount: 2))
        let ready = try await prepared(env, coordinator, data: data)
        let back = try await coordinator.send(ready.id)
        #expect(back.state == .toPrepare)
        #expect(back.partSize == 16 * mib)
        #expect(await transport.startCalls.isEmpty)

        let again = try await coordinator.prepare(ready.id, from: MemoryChunkSource(data: data))
        #expect(again.plan?.partCount == 2)
        let sending = try await coordinator.send(ready.id)
        #expect(sending.uploadID == existing)
        await transport.deliverAll()
        #expect(try await item(coordinator, ready.id).state == .delivered)
        #expect(await env.regia.assembled(existing) == data)
    }

    // MARK: - Refusals and waits

    struct Refusal: Sendable, CustomTestStringConvertible {
        let error: MobileAPIError
        let reason: StopReason
        var testDescription: String { "\(error) → \(reason.rawValue)" }
    }

    static let refusals: [Refusal] = [
        Refusal(error: .api(ContractFixtures.error(.noEventOpen)), reason: .noEventOpen),
        Refusal(error: .api(ContractFixtures.error(.notAssigned)), reason: .notAssigned),
        Refusal(error: .api(ContractFixtures.error(.fileTooLarge)), reason: .fileTooLarge),
        Refusal(error: .api(ContractFixtures.error(.formatNotAllowed)), reason: .formatNotAllowed),
        Refusal(error: .api(ContractFixtures.error(.diskFull)), reason: .regiaDiskFull),
        Refusal(error: .api(ContractFixtures.error(.notImplemented)), reason: .regiaNotReady),
        Refusal(error: .api(ContractFixtures.error(.internalError)), reason: .regiaNotReady),
        Refusal(error: .api(ContractFixtures.error(.deviceRevoked)), reason: .pairingLost),
        Refusal(error: .api(ContractFixtures.error(.deviceUnknown)), reason: .pairingLost),
        Refusal(error: .api(ContractFixtures.error(.validationError)), reason: .refused),
        Refusal(error: .transport(.timedOut), reason: .regiaUnreachable),
        Refusal(error: .serverIdentityMismatch, reason: .serverIdentityChanged),
    ]

    @Test("every refusal of POST /uploads stops the item with its reason; parts stay for a later retry",
          arguments: refusals)
    func openRefusals(_ refusal: Refusal) async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        await env.regia.set(openErrors: [refusal.error])
        let ready = try await prepared(env, coordinator, data: testBytes(count: fileSize))
        let stopped = try await coordinator.send(ready.id)
        #expect(stopped.state == .stopped)
        #expect(stopped.stopReason == refusal.reason)
        if case .api(let api) = refusal.error {
            #expect(stopped.stopText == api.message, "the regia's Italian sentence is shown as it is")
        } else {
            #expect(stopped.stopText == refusal.reason.label)
        }
        #expect(await transport.startCalls.isEmpty)
        #expect(env.staging.existingParts(for: ready.id) == [0, 1, 2])
        #expect(env.secrets.keys.isEmpty)
    }

    @Test("no evening open (from GET /me): the item waits, then goes when the evening opens")
    func noEveningThenEvening() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        await env.regia.set(
            me: MeOut(deviceID: "nZD7qyLolFzSogA0227i5w", deviceName: "x", label: nil, assigned: false, event: nil))
        let ready = try await prepared(env, coordinator, data: testBytes(count: fileSize))
        var now = try await coordinator.send(ready.id)
        #expect(now.state == .stopped && now.stopReason == .noEventOpen)
        #expect(await env.regia.openCalls.isEmpty, "no POST without an evening")

        await env.regia.set(
            me: MeOut(
                deviceID: "nZD7qyLolFzSogA0227i5w", deviceName: "x", label: nil, assigned: false,
                event: EventRef(eventID: "evt_1", name: "Serata")))
        try await coordinator.retryWaiting()
        now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped && now.stopReason == .notAssigned)

        await env.regia.set(
            me: MeOut(
                deviceID: "nZD7qyLolFzSogA0227i5w", deviceName: "x", label: "CAM2", assigned: true,
                event: EventRef(eventID: "evt_1", name: "Serata")))
        try await coordinator.retryWaiting()
        #expect(try await item(coordinator, ready.id).state == .sending)
        await transport.deliverAll()
        #expect(try await item(coordinator, ready.id).state == .delivered)
    }

    @Test("event_changed: read GET /me again and open in the new evening")
    func eventChanged() async throws {
        let env = TestEnvironment()
        let (coordinator, _) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: fileSize))
        // The phone's cached evening is evt_1; the regia now has evt_2.
        _ = try await coordinator.send(
            try await prepared(env, coordinator, data: testBytes(count: 9_000_000, seed: 7), recording: "pk1-other").id)
        await env.regia.set(
            me: MeOut(
                deviceID: "nZD7qyLolFzSogA0227i5w", deviceName: "x", label: "CAM1", assigned: true,
                event: EventRef(eventID: "evt_2", name: "Serata 2")))
        let sending = try await coordinator.send(ready.id)
        #expect(sending.state == .sending)
        #expect(sending.eventID == "evt_2")
        #expect(await env.regia.openCalls.map(\.eventID) == ["evt_1", "evt_1", "evt_2"])
        #expect(await env.regia.meCalls == 2)
    }

    @Test("checked before any copy: a format the regia refuses, or over 20 GB")
    func localPrecheck() async throws {
        let env = TestEnvironment()
        let (coordinator, _) = try await env.launch()
        let avi = try await coordinator.enqueue(env.video("clip.avi", recording: "pk1-avi"))
        #expect(avi.state == .stopped && avi.stopReason == .formatNotAllowed)
        let huge = try await coordinator.enqueue(env.video(recording: "pk1-huge", size: 20_000_000_001))
        #expect(huge.state == .stopped && huge.stopReason == .fileTooLarge)
        let ok = try await coordinator.enqueue(env.video("clip.m4v", recording: "pk1-ok", size: 20_000_000_000))
        #expect(ok.state == .toPrepare)
        #expect(env.staging.itemIDsOnDisk().isEmpty)
    }

    // MARK: - Preparation stops

    @Test("not enough space on the phone: stopped before writing anything")
    func notEnoughSpace() async throws {
        var env = TestEnvironment()
        env.freeSpace = FixedFreeSpace(bytes: Int64(fileSize) + SpaceCheck.margin - 1)
        let (coordinator, _) = try await env.launch()
        let item = try await coordinator.enqueue(env.video(size: Int64(fileSize)))
        let stopped = try await coordinator.prepare(item.id, from: MemoryChunkSource(data: testBytes(count: fileSize)))
        #expect(stopped.state == .stopped && stopped.stopReason == .phoneSpaceLow)
        #expect(env.staging.itemIDsOnDisk().isEmpty)
        // «Riprova» writes the parts from scratch.
        #expect(try await coordinator.retry(item.id).state == .toPrepare)
    }

    @Test("original only in iCloud, or unreadable: stopped with the reason, partial parts deleted",
          arguments: [(ChunkSourceError.notOnDevice, StopReason.originalInICloud),
                      (ChunkSourceError.unreadable, StopReason.originalUnavailable)])
    func sourceFailures(_ failure: ChunkSourceError, _ reason: StopReason) async throws {
        let env = TestEnvironment()
        let (coordinator, _) = try await env.launch()
        let item = try await coordinator.enqueue(env.video())
        let source = MemoryChunkSource(data: testBytes(count: fileSize), chunkSize: Int(mib), failAfter: (Int(10 * mib), failure))
        let stopped = try await coordinator.prepare(item.id, from: source)
        #expect(stopped.state == .stopped && stopped.stopReason == reason)
        #expect(env.staging.itemIDsOnDisk().isEmpty)
    }

    // MARK: - Part failures

    @Test("a part that fails is sent again alone; the others are untouched")
    func partFailureRetriesOnlyThatPart() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let data = testBytes(count: fileSize)
        let ready = try await prepared(env, coordinator, data: data)
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        await transport.deliver(uploadID, 0)
        await transport.fail(uploadID, 1, with: .api(ContractFixtures.error(.checksumMismatch)))
        #expect(await transport.startCalls == [[0, 1, 2], [1]])
        await transport.fail(uploadID, 2, with: .transport(.networkConnectionLost))
        #expect(await transport.startCalls == [[0, 1, 2], [1], [2]])
        #expect(await env.sleeper.waits == [.seconds(2), .seconds(2)])
        await transport.deliverAll()
        #expect(try await item(coordinator, ready.id).state == .delivered)
        #expect(await env.regia.assembled(uploadID) == data)
    }

    @Test("a part the regia keeps refusing (checksum): stopped, parts written again on retry")
    func checksumExhausted() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: fileSize))
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        for _ in 0..<env.configuration.maxPartAttempts {
            await transport.fail(uploadID, 0, with: .api(ContractFixtures.error(.checksumMismatch)))
        }
        let now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped && now.stopReason == .uploadFailed)
        #expect(await transport.cancelCalls.contains(uploadID))
        #expect(env.staging.itemIDsOnDisk().isEmpty)
        #expect(try await coordinator.retry(ready.id).state == .toPrepare)
    }

    @Test("the upload token is no longer valid: the upload is reopened (new token) and resumed")
    func uploadTokenInvalid() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let data = testBytes(count: fileSize)
        let ready = try await prepared(env, coordinator, data: data)
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        await transport.deliver(uploadID, 0)
        await env.regia.forgetTokens(uploadID)
        await transport.deliver(uploadID, 1)  // refused: token_invalid
        #expect(await env.regia.openCalls.count == 2)
        #expect(try await item(coordinator, ready.id).state == .sending)
        await transport.deliverAll()
        #expect(try await item(coordinator, ready.id).state == .delivered)
        #expect(await env.regia.assembled(uploadID) == data)
    }

    @Test("phone revoked: every queued and sending item stops, pair again")
    func revoked() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let a = try await prepared(env, coordinator, data: testBytes(count: fileSize))
        let b = try await prepared(env, coordinator, data: testBytes(count: 9_000_000, seed: 3), recording: "pk1-b")
        let uploadID = try #require(try await coordinator.send(a.id).uploadID)
        await transport.fail(uploadID, 0, with: .api(ContractFixtures.error(.deviceRevoked)))
        #expect(try await item(coordinator, a.id).stopReason == .pairingLost)
        #expect(try await item(coordinator, b.id).stopReason == .pairingLost)
        #expect(await transport.pending().isEmpty)
    }

    @Test("the regia's whole-file check fails: stopped, the next try is a new upload with new parts")
    func wholeFileCheckFails() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        await env.regia.set(failVerification: true)
        let data = testBytes(count: fileSize)
        let ready = try await prepared(env, coordinator, data: data)
        let first = try #require(try await coordinator.send(ready.id).uploadID)
        await transport.deliverAll()
        var now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped && now.stopReason == .uploadFailed)
        #expect(now.stopText?.contains("checksum_mismatch") == true)
        #expect(env.staging.itemIDsOnDisk().isEmpty)
        #expect(env.secrets.keys.isEmpty)

        await env.regia.set(failVerification: false)
        now = try await coordinator.retry(ready.id)
        #expect(now.state == .toPrepare)
        _ = try await coordinator.prepare(ready.id, from: MemoryChunkSource(data: data))
        let second = try #require(try await coordinator.send(ready.id).uploadID)
        #expect(second != first)
        await transport.deliverAll()
        #expect(try await item(coordinator, ready.id).state == .delivered)
    }

    @Test("cancelled by the regia while sending")
    func cancelledByRegia() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: fileSize))
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        await env.regia.cancelFromRegia(uploadID)
        await transport.deliver(uploadID, 0)  // 409 upload_closed → ask the status
        let now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped && now.stopReason == .cancelledByRegia)
        #expect(env.staging.itemIDsOnDisk().isEmpty)
    }

    // MARK: - Cancel

    @Test("cancel: on the regia too, every file and token gone")
    func cancel() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: fileSize))
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        let cancelled = try await coordinator.cancel(ready.id)
        #expect(cancelled.state == .cancelled)
        #expect(await env.regia.upload(uploadID)?.status == .cancelled)
        #expect(await transport.pending().isEmpty)
        #expect(env.staging.itemIDsOnDisk().isEmpty)
        #expect(env.secrets.keys.isEmpty)
        // A late event of the cancelled upload changes nothing.
        await coordinator.handle(PartEvent(uploadID: uploadID, index: 0, result: .failure(.transport(.timedOut))))
        #expect(try await item(coordinator, ready.id).state == .cancelled)
    }

    @Test("cancel of a video the regia already delivered: it stays «consegnato»")
    func cancelTooLate() async throws {
        var env = TestEnvironment()
        env.configuration.maxStatusPolls = 0
        let (coordinator, transport) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: fileSize))
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        await transport.deliverAll()
        // The regia delivered; the phone has not polled yet.
        _ = try await env.regia.uploadStatus(uploadID: uploadID)
        #expect(try await item(coordinator, ready.id).state == .sending)
        let after = try await coordinator.cancel(ready.id)
        #expect(after.state == .delivered)
    }

    // MARK: - Concurrent events

    @Test("parts finishing at the same time (reentrant queue): delivered once, every part confirmed")
    func concurrentConfirmations() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let data = testBytes(count: fileSize)
        let ready = try await prepared(env, coordinator, data: data)
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<3 {
                group.addTask { await transport.deliver(uploadID, index) }
            }
        }
        let now = try await item(coordinator, ready.id)
        #expect(now.state == .delivered)
        #expect(now.confirmedParts == [0, 1, 2])
        #expect(await env.regia.assembled(uploadID) == data)
    }

    @Test("every part refused at once for a stale token: the upload is reopened a bounded number of times")
    func concurrentStaleTokens() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let data = testBytes(count: fileSize)
        let ready = try await prepared(env, coordinator, data: data)
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        await env.regia.forgetTokens(uploadID)
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<3 {
                group.addTask { await transport.deliver(uploadID, index) }
            }
        }
        let opens = await env.regia.openCalls.count
        // Measured: 2 with the guard on the move back to «in coda», 4 without
        // it (every refused part reopened). 3 leaves room for scheduling.
        #expect(opens >= 2 && opens <= 3, "the first open, then one reopen for the whole wave (\(opens))")
        #expect(try await item(coordinator, ready.id).state == .sending)
        #expect(Set(await transport.pending().map(\.index)) == [0, 1, 2], "every part queued again, with the new token")
        await transport.deliverAll()
        #expect(try await item(coordinator, ready.id).state == .delivered)
        #expect(await env.regia.assembled(uploadID) == data)
    }

    @Test("the staging folder exists after attach and is excluded from backups")
    func stagingExcludedFromBackup() async throws {
        let env = TestEnvironment()
        _ = try await env.launch()
        let values = try env.staging.root.resourceValues(forKeys: [.isExcludedFromBackupKey, .isDirectoryKey])
        #expect(values.isDirectory == true)
        #expect(values.isExcludedFromBackup == true)
    }

    // MARK: - Pump

    @Test("runOnce prepares few videos at a time and sends what is ready")
    func runOnce() async throws {
        var env = TestEnvironment()
        env.configuration.maxItemsWithParts = 2
        let (coordinator, transport) = try await env.launch()
        var sources: [String: Data] = [:]
        for n in 0..<3 {
            let data = testBytes(count: 9_000_000 + n, seed: UInt64(n + 1))
            sources["pk1-\(n)"] = data
            try await coordinator.enqueue(env.video(recording: "pk1-\(n)"))
        }
        let snapshot = sources
        try await coordinator.runOnce { item in snapshot[item.recordingID].map { MemoryChunkSource(data: $0) } }
        func states() async throws -> [TransferState] {
            try await coordinator.store.items().sorted { $0.recordingID < $1.recordingID }.map(\.state)
        }
        #expect(try await states() == [.sending, .sending, .toPrepare])
        await transport.deliverAll()
        try await coordinator.runOnce { item in snapshot[item.recordingID].map { MemoryChunkSource(data: $0) } }
        await transport.deliverAll()
        #expect(try await states() == [.delivered, .delivered, .delivered])
    }

    // MARK: - Mapping

    @Test("error → stop reason: unknown codes follow their HTTP status")
    func mapping() {
        #expect(UploadRules.stopReason(for: .api(APIError(httpStatus: 503, code: .unknown("busy"), message: "x"))) == .regiaNotReady)
        #expect(UploadRules.stopReason(for: .api(APIError(httpStatus: 418, code: .unknown("teapot"), message: "x"))) == .refused)
        #expect(UploadRules.stopReason(for: .api(ContractFixtures.error(.eventChanged))) == .noEventOpen)
        #expect(UploadRules.stopReason(for: .api(ContractFixtures.error(.sessionExpired))) == .regiaNotReady)
        #expect(UploadRules.stopReason(for: .invalidResponse(httpStatus: 200)) == .refused)
        #expect(UploadRules.refusal(originalName: "A.MOV", size: nil) == nil)
        #expect(UploadRules.refusal(originalName: "a.Mp4", size: 1) == nil)
        #expect(UploadRules.refusal(originalName: "noext", size: 1) == .formatNotAllowed)
    }
}
