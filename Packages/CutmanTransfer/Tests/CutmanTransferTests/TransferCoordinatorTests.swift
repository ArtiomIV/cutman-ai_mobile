import CutmanProtocol
import Foundation
import Testing

@testable import CutmanTransfer

/// 20 MiB + a bit in 8 MiB parts: three parts, the last one short.
private let fileSize = Int(20 * mib) + 4321

@Suite("Queue against a fake regia", .timeLimit(.minutes(1)))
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
        await env.settle()
        var now = try await item(coordinator, ready.id)
        #expect(now.confirmedParts == [1])
        #expect(env.staging.existingParts(for: ready.id) == [0, 2], "a confirmed part's file is deleted at once")
        #expect(now.state == .sending)

        await transport.deliver(uploadID, 0)
        await env.settle()
        await transport.deliver(uploadID, 2)
        await env.settle()
        now = try await item(coordinator, ready.id)
        #expect(now.state == .delivered)
        #expect(now.deliveredAt != nil)
        #expect(!now.alreadyReceived)
        #expect(await env.regia.assembled(uploadID) == data)
        #expect(await env.regia.upload(uploadID)?.status == .delivered)
        #expect(!FileManager.default.fileExists(atPath: env.staging.directory(for: ready.id).path))
        #expect(env.secrets.keys.isEmpty)
    }

    @Test("the app's scheduler (real tasks, real waits) carries an upload to «consegnato»")
    func realScheduler() async throws {
        var env = TestEnvironment()
        env.configuration.statusPollInterval = .milliseconds(5)
        env.configuration.retryDelay = .milliseconds(5)
        await env.regia.set(verifyingPolls: 2)
        let store = TransferStore(modelContainer: try TransferStore.makeContainer(url: env.storeURL))
        let transport = FakePartTransport(regia: env.regia)
        let coordinator = TransferCoordinator(
            store: store, server: env.regia, transport: transport, staging: env.staging,
            tokens: UploadTokenVault(store: env.secrets), freeSpace: env.freeSpace, configuration: env.configuration)
        await coordinator.attach()
        let data = testBytes(count: fileSize)
        let ready = try await prepared(env, coordinator, data: data)
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        await transport.fail(uploadID, 1, with: .transport(.networkConnectionLost))  // resent after a real wait
        // Generous: right after a boot the whole suite took 20 s instead of 5.
        let deadline = ContinuousClock.now + .seconds(40)
        while try await item(coordinator, ready.id).state != .delivered, ContinuousClock.now < deadline {
            await transport.deliverAll()
            try await Task.sleep(for: .milliseconds(5))
        }
        let last = try await item(coordinator, ready.id)
        let asked = await env.regia.statusCalls
        #expect(last.state == .delivered, "\(last.state), \(String(describing: last.stopReason)), asked \(asked) times")
        #expect(await env.regia.assembled(uploadID) == data)
        #expect(await transport.startCalls == [[0, 1, 2], [1]])
    }

    @Test("all parts in but the regia still verifying: never «consegnato» before `delivered`")
    func neverDeliveredBeforeTheRegiaSaysSo() async throws {
        var env = TestEnvironment()
        env.configuration.maxStatusPolls = 3
        let (coordinator, transport) = try await env.launch()
        await env.regia.set(verifyingPolls: 5)
        let ready = try await prepared(env, coordinator, data: testBytes(count: fileSize))
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        await env.drive(transport)

        var now = try await item(coordinator, ready.id)
        #expect(now.state == .sending, "3 checks, all `verifying`: still in invio")
        #expect(now.missingParts.isEmpty)
        #expect(await env.regia.statusCalls == 3)
        #expect(env.scheduler.waits == [env.configuration.statusPollInterval, env.configuration.statusPollInterval])

        await coordinator.refresh(ready.id)
        await env.settle()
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
        await env.settle()
        await transport.deliver(uploadID, 2)
        await env.settle()
        // The Wi-Fi drops: part 1 keeps failing until the item stops.
        for _ in 0..<env.configuration.maxPartAttempts {
            await transport.fail(uploadID, 1, with: .transport(.notConnectedToInternet))
            await env.settle()
        }
        var now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped)
        #expect(now.stopReason == .regiaUnreachable)
        #expect(now.stopReason?.clearsByItself == true)
        #expect(env.staging.existingParts(for: ready.id) == [1], "the unsent part stays on the phone")

        try await coordinator.retryWaiting()
        await env.settle()
        now = try await item(coordinator, ready.id)
        #expect(now.state == .sending)
        #expect(now.uploadID == uploadID, "same recording: the regia resumed the same upload")
        #expect(await env.regia.openCalls.count == 2)
        #expect(await transport.pending().map(\.index) == [1])

        await env.drive(transport)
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
            await env.settle()
            // Forced quit: iOS cancels every task, the process dies.
            await transport.dropEverything()
        }
        let (coordinator, transport) = try await env.launch()
        #expect(try await item(coordinator, id).state == .sending)
        try await coordinator.resumeAfterLaunch()
        await env.settle()
        #expect(await transport.startCalls == [[0, 2]])
        await env.drive(transport)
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
        await env.settle()
        #expect(await transport.startCalls == [[0, 1]])
        #expect(try await item(coordinator, ready.id).confirmedParts == [2])
        #expect(env.staging.existingParts(for: ready.id) == [0, 1])
    }

    @Test("crash mid-preparation: the relaunch keeps the full parts, and the next preparation only checks them")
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
            // ...the process dies here (T16.13: iOS killed it in the background).
        }
        #expect(env.staging.existingParts(for: id) == [0, 1])
        let part0 = env.staging.partURL(for: id, index: 0)
        let written = try FileManager.default.attributesOfItem(atPath: part0.path)[.modificationDate] as? Date
        let (coordinator, _) = try await env.launch()
        try await coordinator.resumeAfterLaunch()
        await env.settle()
        let now = try await item(coordinator, id)
        #expect(now.state == .toPrepare)
        #expect(env.staging.existingParts(for: id) == [0, 1], "kept for the next preparation")
        let data = testBytes(count: fileSize)
        let ready = try await coordinator.prepare(id, from: MemoryChunkSource(data: data))
        #expect(ready.state == .queued && ready.sha256 == sha256Hex(data))
        #expect(ready.partHashes.count == Int((Int64(fileSize) + 8 * mib - 1) / (8 * mib)))
        #expect(
            try FileManager.default.attributesOfItem(atPath: part0.path)[.modificationDate] as? Date == written,
            "the full part of the first attempt was not written again")
        for (index, hash) in ready.partHashes.enumerated() {
            #expect(sha256Hex(try Data(contentsOf: env.staging.partURL(for: id, index: index))) == hash)
        }
    }

    @Test("crash mid-preparation, then the video changed: the next preparation writes what differs")
    func crashMidPreparationChangedSource() async throws {
        let env = TestEnvironment()
        let id: UUID
        do {
            let (coordinator, _) = try await env.launch()
            let item = try await coordinator.enqueue(env.video())
            id = item.id
            try await coordinator.store.update(id, event: .startPreparation)
            let writer = try PartWriter(directory: env.staging.directory(for: id), partSize: 8 * mib)
            try writer.append(testBytes(count: Int(9 * mib), seed: 77))
        }
        let (coordinator, _) = try await env.launch()
        try await coordinator.resumeAfterLaunch()
        await env.settle()
        let data = testBytes(count: fileSize)
        let ready = try await coordinator.prepare(id, from: MemoryChunkSource(data: data))
        #expect(ready.state == .queued && ready.sha256 == sha256Hex(data))
        for (index, hash) in ready.partHashes.enumerated() {
            #expect(sha256Hex(try Data(contentsOf: env.staging.partURL(for: id, index: index))) == hash)
        }
    }

    @Test("relaunch removes part folders that belong to no live item")
    func leftoverFoldersRemoved() async throws {
        let env = TestEnvironment()
        let (coordinator, _) = try await env.launch()
        let orphan = UUID()
        try FileManager.default.createDirectory(at: env.staging.directory(for: orphan), withIntermediateDirectories: true)
        try await coordinator.resumeAfterLaunch()
        await env.settle()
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
        await env.settle()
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
        await env.drive(transport)
        #expect(try await item(coordinator, ready.id).state == .delivered)
        #expect(await env.regia.assembled(existing) == data)
    }

    // MARK: - Refusals and waits

    struct Refusal: Sendable, CustomTestStringConvertible {
        let error: MobileAPIError
        let reason: StopReason
        var testDescription: String { "\(error) → \(reason.rawValue)" }
    }

    @Test("an answer that is not the regia's leaves neither a code nor a sentence")
    func answers() {
        let page = APIError.from(httpStatus: 400, body: Data("Bad Request".utf8))
        #expect(page.code == .validationError)
        #expect(UploadRules.answer(for: .api(page)) == nil)
        #expect(UploadRules.answer(for: .transport(.timedOut)) == nil)
        let refused = ContractFixtures.error(.validationError)
        #expect(
            UploadRules.answer(for: .api(refused)) == RegiaAnswer(code: .validationError, message: refused.message))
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
            #expect(stopped.stopText == api.message, "the regia's Italian sentence is saved as it is")
            #expect(stopped.stopCode == api.code, "and its code, for the screen")
        } else {
            #expect(stopped.stopCode == nil)
            #expect(stopped.stopText == refusal.reason.label)
        }
        #expect(await transport.startCalls.isEmpty)
        #expect(env.staging.existingParts(for: ready.id) == [0, 1, 2])
        #expect(env.secrets.keys.isEmpty)
    }

    @Test("another key at the regia's address (another regia's hotspot on the same IP): a wait, resumed by itself")
    func anotherKeyIsAWait() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        await env.regia.set(openErrors: [.serverIdentityMismatch])
        let ready = try await prepared(env, coordinator, data: testBytes(count: fileSize))
        let stopped = try await coordinator.send(ready.id)
        #expect(stopped.state == .stopped && stopped.stopReason == .serverIdentityChanged)
        #expect(env.staging.existingParts(for: ready.id) == [0, 1, 2], "the parts stay")
        try await coordinator.retryWaiting()  // the pinned regia answers again
        await env.settle()
        #expect(try await item(coordinator, ready.id).state == .sending)
        await env.drive(transport)
        #expect(try await item(coordinator, ready.id).state == .delivered)
    }

    @Test("a part refused by the pin: the item waits with its parts, and resumes by itself")
    func partPinRefusedIsAWait() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: fileSize))
        let sending = try await coordinator.send(ready.id)
        let uploadID = try #require(sending.uploadID)
        await transport.fail(uploadID, 0, with: .serverIdentityMismatch)
        await env.settle()
        let now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped && now.stopReason == .serverIdentityChanged)
        #expect(now.stopReason?.clearsByItself == true)
        #expect(env.staging.existingParts(for: ready.id) == [0, 1, 2])
        try await coordinator.retryWaiting()
        await env.settle()
        await env.drive(transport)
        #expect(try await item(coordinator, ready.id).state == .delivered)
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
        await env.settle()
        now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped && now.stopReason == .notAssigned)

        await env.regia.set(
            me: MeOut(
                deviceID: "nZD7qyLolFzSogA0227i5w", deviceName: "x", label: "CAM2", assigned: true,
                event: EventRef(eventID: "evt_1", name: "Serata")))
        try await coordinator.retryWaiting()
        await env.settle()
        #expect(try await item(coordinator, ready.id).state == .sending)
        await env.drive(transport)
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

    // MARK: - Evening change (ARCHITETTURA § 6.2)

    @Test("evening changed mid-upload: stopped «serata cambiata», no POST in the new evening, resumed in its own")
    func eveningChangedMidUpload() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let data = testBytes(count: fileSize)
        let ready = try await prepared(env, coordinator, data: data)
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        await transport.deliver(uploadID, 0)
        await env.settle()

        await env.regia.openEvening("evt_2")
        await transport.deliver(uploadID, 1)  // the new evening's DB: upload_not_found
        await env.settle()
        var now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped && now.stopReason == .eventChanged)
        #expect(now.stopText == StopReason.eventChanged.label)
        #expect(now.uploadID == uploadID && now.eventID == "evt_1", "the upload stays bound to its evening")
        #expect(now.confirmedParts == [0])
        #expect(env.staging.existingParts(for: ready.id) == [1, 2], "the parts stay on the phone")
        #expect(await transport.pending().isEmpty)

        // The wait clears by itself only when the evening comes back.
        try await coordinator.retryWaiting()
        await env.settle()
        now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped && now.stopReason == .eventChanged)
        #expect(await env.regia.openCalls.count == 1, "never opened in the new evening by itself")
        #expect(env.staging.existingParts(for: ready.id) == [1, 2])

        await env.regia.openEvening("evt_1")
        try await coordinator.retryWaiting()
        await env.settle()
        now = try await item(coordinator, ready.id)
        #expect(now.state == .sending)
        #expect(now.uploadID == uploadID, "same evening, same recording: the same upload resumes")
        #expect(await env.regia.openCalls.map(\.eventID) == ["evt_1", "evt_1"])
        #expect(await transport.pending().map(\.index) == [1, 2])
        await env.drive(transport)
        #expect(try await item(coordinator, ready.id).state == .delivered)
        #expect(await env.regia.assembled(uploadID) == data)
    }

    @Test("relaunch after an evening change: it waits, then «rimanda nella serata nuova» opens a new upload there")
    func relaunchAfterEveningChangeThenResend() async throws {
        let env = TestEnvironment()
        let data = testBytes(count: fileSize)
        let id: UUID
        let oldUpload: String
        do {
            let (coordinator, transport) = try await env.launch()
            let ready = try await prepared(env, coordinator, data: data)
            id = ready.id
            oldUpload = try #require(try await coordinator.send(ready.id).uploadID)
            await transport.deliver(oldUpload, 1)
            await env.settle()
            await transport.dropEverything()
        }
        await env.regia.openEvening("evt_2")
        let (coordinator, transport) = try await env.launch()
        try await coordinator.resumeAfterLaunch()
        await env.settle()
        var now = try await item(coordinator, id)
        #expect(now.state == .stopped && now.stopReason == .eventChanged)
        #expect(now.uploadID == oldUpload && now.confirmedParts == [1])
        #expect(env.staging.existingParts(for: id) == [0, 2])
        #expect(await env.regia.openCalls.count == 1)
        #expect(await transport.startCalls.isEmpty)

        // Part 1 was confirmed by the old evening and deleted: copy again.
        now = try await coordinator.resendInCurrentEvening(id)
        #expect(now.state == .toPrepare)
        #expect(now.uploadID == nil && now.eventID == nil && now.confirmedParts.isEmpty)
        #expect(env.secrets.keys.isEmpty, "the old upload's token is gone")
        _ = try await coordinator.prepare(id, from: MemoryChunkSource(data: data))
        now = try await coordinator.send(id)
        let newUpload = try #require(now.uploadID)
        #expect(newUpload != oldUpload)
        #expect(now.eventID == "evt_2")
        #expect(await env.regia.openCalls.map(\.eventID) == ["evt_1", "evt_2"])
        #expect(await transport.startCalls == [[0, 1, 2]])
        await env.drive(transport)
        #expect(try await item(coordinator, id).state == .delivered)
        #expect(await env.regia.assembled(newUpload) == data)
        // The half upload stays in its evening, untouched.
        let old = try #require(await env.regia.upload(oldUpload))
        #expect(old.eventID == "evt_1" && old.status == .receiving && Array(old.parts.keys) == [1])
        #expect(await env.regia.cancelCalls == 0)
    }

    @Test("«rimanda nella serata nuova» with every part still on the phone: no new copy")
    func resendKeepsTheParts() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let data = testBytes(count: fileSize)
        let ready = try await prepared(env, coordinator, data: data)
        let oldUpload = try #require(try await coordinator.send(ready.id).uploadID)
        await env.regia.openEvening("evt_2")
        await coordinator.refresh(ready.id)  // GET /uploads/{id}: upload_not_found
        await env.settle()
        var now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped && now.stopReason == .eventChanged)
        #expect(await transport.cancelCalls.contains(oldUpload), "the old parts in flight are stopped")

        now = try await coordinator.resendInCurrentEvening(ready.id)
        #expect(now.state == .sending)
        let newUpload = try #require(now.uploadID)
        #expect(newUpload != oldUpload && now.eventID == "evt_2")
        #expect(env.secrets.keys == ["upload-token." + newUpload])
        #expect(await transport.pending().map(\.uploadID) == [newUpload, newUpload, newUpload])
        await env.drive(transport)
        #expect(try await item(coordinator, ready.id).state == .delivered)
        #expect(await env.regia.assembled(newUpload) == data)
    }

    @Test("«rimanda nella serata nuova» is refused unless the item is stopped")
    func resendOnlyWhenStopped() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: fileSize))
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        await #expect(throws: TransferStoreError.self) { try await coordinator.resendInCurrentEvening(ready.id) }
        await env.drive(transport)
        await #expect(throws: TransferStoreError.self) { try await coordinator.resendInCurrentEvening(ready.id) }
        let now = try await item(coordinator, ready.id)
        #expect(now.state == .delivered && now.uploadID == uploadID)
        #expect(await env.regia.openCalls.count == 1)
    }

    @Test("same evening, upload lost by the regia: reopened at once as a new upload")
    func sameEveningUploadNotFoundReopens() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let data = testBytes(count: fileSize)
        let ready = try await prepared(env, coordinator, data: data)
        let lost = try #require(try await coordinator.send(ready.id).uploadID)
        await env.regia.drop(lost)
        let meBefore = await env.regia.meCalls
        // Every queued part fails at the same time with upload_not_found.
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<3 {
                group.addTask { await transport.deliver(lost, index) }
            }
        }
        #expect(await env.regia.meCalls == meBefore, "the events never wait for GET /me: it is a scheduled step")
        await env.settle()
        let now = try await item(coordinator, ready.id)
        #expect(now.state == .sending)
        let reopened = try #require(now.uploadID)
        #expect(reopened != lost && now.eventID == "evt_1")
        #expect(await env.regia.openCalls.map(\.eventID) == ["evt_1", "evt_1"], "reopened once, not per part: the item no longer holds the lost upload")
        await env.drive(transport)
        #expect(try await item(coordinator, ready.id).state == .delivered)
        #expect(await env.regia.assembled(reopened) == data)
    }

    @Test("an item never opened on the regia goes to the evening open now")
    func neverOpenedGoesToTheCurrentEvening() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: fileSize))
        await env.regia.openEvening(nil)
        var now = try await coordinator.send(ready.id)
        #expect(now.state == .stopped && now.stopReason == .noEventOpen && now.eventID == nil)
        await env.regia.openEvening("evt_2")
        try await coordinator.retryWaiting()
        await env.settle()
        now = try await item(coordinator, ready.id)
        #expect(now.state == .sending && now.eventID == "evt_2")
        await env.drive(transport)
        #expect(try await item(coordinator, ready.id).state == .delivered)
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

    /// A source that stops with `CancellationError` once `after` bytes went.
    struct CancelledSource: ChunkSource {
        let data: Data
        let after: Int

        func read(_ onChunk: @escaping @Sendable (Data) throws -> Void) async throws {
            var offset = 0
            while offset < data.count {
                if offset >= after { throw CancellationError() }
                let end = min(offset + Int(mib), data.count)
                try onChunk(data.subdata(in: offset..<end))
                offset = end
            }
        }
    }

    @Test("a preparation cut short from outside (the end of a background wake): parts and journal kept, back to «da preparare», then resumed",
          arguments: [true, false])
    func preparationInterrupted(byCancellationError: Bool) async throws {
        let env = TestEnvironment()
        let (coordinator, _) = try await env.launch()
        let queued = try await coordinator.enqueue(env.video())
        let data = testBytes(count: fileSize)
        let cut = Int(9 * mib)
        let source: any ChunkSource = byCancellationError
            ? CancelledSource(data: data, after: cut)
            : MemoryChunkSource(data: data, chunkSize: Int(mib), failAfter: (cut, .cancelled))
        let back = try await coordinator.prepare(queued.id, from: source)
        #expect(back.state == .toPrepare, "never «originale non disponibile»")
        #expect(back.stopReason == nil)
        #expect(env.staging.existingParts(for: queued.id).contains(0), "the full part stays")
        let journal = env.staging.directory(for: queued.id).appendingPathComponent("parts.json")
        #expect(FileManager.default.fileExists(atPath: journal.path), "the journal stays")
        let part0 = env.staging.partURL(for: queued.id, index: 0)
        let written = try FileManager.default.attributesOfItem(atPath: part0.path)[.modificationDate] as? Date
        let ready = try await coordinator.prepare(queued.id, from: MemoryChunkSource(data: data))
        #expect(ready.state == .queued && ready.sha256 == sha256Hex(data))
        #expect(
            try FileManager.default.attributesOfItem(atPath: part0.path)[.modificationDate] as? Date == written,
            "the kept part was not written again")
        #expect(!FileManager.default.fileExists(atPath: journal.path), "saved «pronto»: the journal is gone")
    }

    @Test("the space check counts the parts already written; «poco spazio» keeps them, and «Riprova» goes on from them")
    func spaceCheckCountsKeptParts() async throws {
        let env = TestEnvironment()
        let (first, _) = try await env.launch()
        let queued = try await first.enqueue(env.video(size: Int64(fileSize)))
        let data = testBytes(count: fileSize)
        let cut = MemoryChunkSource(data: data, chunkSize: Int(mib), failAfter: (Int(9 * mib), .cancelled))
        #expect(try await first.prepare(queued.id, from: cut).state == .toPrepare)
        let onDisk = env.staging.bytesUsed(for: queued.id)
        #expect(onDisk >= 8 * mib)

        // One byte short even counting the kept part: stopped, the part stays.
        var tight = env
        tight.freeSpace = FixedFreeSpace(bytes: Int64(fileSize) - onDisk + SpaceCheck.margin - 1)
        let (second, _) = try await tight.launch()
        let stopped = try await second.prepare(queued.id, from: MemoryChunkSource(data: data))
        #expect(stopped.state == .stopped && stopped.stopReason == .phoneSpaceLow)
        #expect(env.staging.existingParts(for: queued.id).contains(0), "«poco spazio» never wipes the kept parts")
        #expect(try await second.retry(queued.id).state == .toPrepare)
        #expect(env.staging.existingParts(for: queued.id).contains(0), "«Riprova» keeps them too")

        // Enough once the kept part counts (it would not be for the whole file).
        var enough = env
        enough.freeSpace = FixedFreeSpace(bytes: Int64(fileSize) - onDisk + SpaceCheck.margin)
        let (third, _) = try await enough.launch()
        let ready = try await third.prepare(queued.id, from: MemoryChunkSource(data: data))
        #expect(ready.state == .queued && ready.sha256 == sha256Hex(data))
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
        await env.settle()
        await transport.fail(uploadID, 1, with: .api(ContractFixtures.error(.checksumMismatch)))
        await env.settle()
        #expect(await transport.startCalls == [[0, 1, 2], [1]])
        await transport.fail(uploadID, 2, with: .transport(.networkConnectionLost))
        await env.settle()
        #expect(await transport.startCalls == [[0, 1, 2], [1], [2]])
        #expect(env.scheduler.waits == [.seconds(2), .seconds(2)])
        await env.drive(transport)
        #expect(try await item(coordinator, ready.id).state == .delivered)
        #expect(await env.regia.assembled(uploadID) == data)
    }

    @Test(
        "408 request_timeout or 503 server_busy on a part: that part again with growing waits, then a wait that clears",
        arguments: [APIErrorCode.requestTimeout, .serverBusy])
    func transientPartRefusals(code: APIErrorCode) async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let data = testBytes(count: fileSize)
        let ready = try await prepared(env, coordinator, data: data)
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        let refusal = PartFailure.api(ContractFixtures.error(code))
        await transport.fail(uploadID, 1, with: refusal)
        await env.settle()
        await transport.fail(uploadID, 1, with: refusal)
        await env.settle()
        #expect(await transport.startCalls == [[0, 1, 2], [1], [1]], "only that part, again")
        #expect(env.scheduler.waits == [env.configuration.retryDelay, env.configuration.retryDelay * 2])
        #expect(try await item(coordinator, ready.id).state == .sending)

        await transport.fail(uploadID, 1, with: refusal)  // attempts spent
        await env.settle()
        // Only part 1's retries end: the other parts are still on their way.
        var now = try await item(coordinator, ready.id)
        #expect(now.state == .sending)
        #expect(await transport.cancelCalls.isEmpty, "the parts still travelling are not cancelled")
        #expect(await transport.pending().map(\.index) == [0, 2])
        await transport.deliver(uploadID, 0)
        #expect(try await item(coordinator, ready.id).state == .sending)
        await transport.deliver(uploadID, 2)
        await env.settle()
        // Nothing travels any more: the item waits for part 1.
        now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped)
        #expect(now.confirmedParts == [0, 2])
        #expect(now.stopReason == (code == .serverBusy ? .regiaNotReady : .regiaUnreachable))
        #expect(now.stopReason?.clearsByItself == true, "never a hard stop")
        #expect(env.staging.existingParts(for: ready.id) == [1])

        try await coordinator.retryWaiting()
        await env.settle()
        await env.drive(transport)
        now = try await item(coordinator, ready.id)
        #expect(now.state == .delivered)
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
            await env.settle()
        }
        let now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped && now.stopReason == .uploadFailed)
        #expect(await transport.cancelCalls.contains(uploadID))
        #expect(env.staging.itemIDsOnDisk().isEmpty)
        #expect(try await coordinator.retry(ready.id).state == .toPrepare)
    }

    @Test("a part answered 403 not_assigned (phone taken out of the evening): a wait, parts kept, resumed later")
    func partNotAssigned() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let data = testBytes(count: fileSize)
        let ready = try await prepared(env, coordinator, data: data)
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        await transport.deliver(uploadID, 0)
        await env.settle()
        await transport.fail(uploadID, 1, with: .api(ContractFixtures.error(.notAssigned)))
        await env.settle()
        var now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped && now.stopReason == .notAssigned)
        #expect(now.stopReason?.clearsByItself == true, "a wait, not a hard stop")
        #expect(now.stopMessage == ContractFixtures.error(.notAssigned).message, "the regia's own sentence")
        #expect(now.stopCode == .notAssigned)
        #expect(now.uploadID == uploadID, "the upload is kept: it resumes")
        #expect(await transport.cancelCalls.contains(uploadID), "nothing of it left travelling")
        #expect(env.scheduler.waits.isEmpty, "no resend of a refused part")
        #expect(env.staging.existingParts(for: ready.id) == [1, 2], "the parts not confirmed stay")

        // Back in the evening: the pass resumes the same upload with the missing parts only.
        try await coordinator.retryWaiting()
        await env.settle()
        #expect(await transport.startCalls == [[0, 1, 2], [1, 2]])
        await env.drive(transport)
        now = try await item(coordinator, ready.id)
        #expect(now.state == .delivered && now.uploadID == uploadID)
        #expect(await env.regia.assembled(uploadID) == data)
    }

    @Test("a part answered 507 disk_full: «disco della regia pieno», parts kept, the queue resumes by itself after 30 s, 60 s, then every 2 min")
    func partDiskFull() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let data = testBytes(count: fileSize)
        let ready = try await prepared(env, coordinator, data: data)
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        await transport.deliver(uploadID, 0)
        await env.settle()
        await transport.fail(uploadID, 2, with: .api(ContractFixtures.error(.diskFull)))
        var now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped && now.stopReason == .regiaDiskFull)
        #expect(now.stopReason?.clearsByItself == true, "a wait, not a hard stop")
        #expect(now.stopMessage == ContractFixtures.error(.diskFull).message, "the regia's own sentence")
        #expect(now.uploadID == uploadID, "the upload is kept: it resumes")
        #expect(await transport.cancelCalls.contains(uploadID))
        #expect(await transport.pending().isEmpty, "part 1 no longer travels either")
        #expect(env.staging.existingParts(for: ready.id) == [1, 2])
        #expect(env.scheduler.waits == [.seconds(30)], "never resent at once into a full disk")

        // The app's passes leave it alone until its time.
        try await coordinator.retryWaiting()
        #expect(try await item(coordinator, ready.id).state == .stopped)
        #expect(await env.regia.openCalls.count == 1)

        // Still full at each try (POST /uploads answers 507): 60 s, then every 2 min.
        await env.regia.set(openErrors: Array(repeating: .api(ContractFixtures.error(.diskFull)), count: 3))
        for _ in 0..<3 {
            #expect(await env.scheduler.runNext())
            now = try await item(coordinator, ready.id)
            #expect(now.state == .stopped && now.stopReason == .regiaDiskFull)
        }
        #expect(env.scheduler.waits == [.seconds(30), .seconds(60), .seconds(120), .seconds(120)])
        #expect(await env.regia.openCalls.count == 4)
        #expect(env.staging.existingParts(for: ready.id) == [1, 2], "the parts stay on the phone")
        #expect(await transport.startCalls == [[0, 1, 2]], "no part sent into the full disk")

        // Room again: the timed retry resumes the same upload with the missing parts only.
        #expect(await env.scheduler.runNext())
        #expect(await transport.startCalls == [[0, 1, 2], [1, 2]])
        #expect(try await item(coordinator, ready.id).uploadID == uploadID)
        await env.drive(transport)
        now = try await item(coordinator, ready.id)
        #expect(now.state == .delivered)
        #expect(await env.regia.assembled(uploadID) == data)
        #expect(env.scheduler.pendingSteps == 0)
    }

    @Test("«Riprova» on «disco della regia pieno» is the shortcut: resumed now, the timed retry then does nothing")
    func diskFullManualRetry() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let data = testBytes(count: fileSize)
        let ready = try await prepared(env, coordinator, data: data)
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        await transport.fail(uploadID, 1, with: .api(ContractFixtures.error(.diskFull)))
        #expect(try await item(coordinator, ready.id).stopReason == .regiaDiskFull)
        #expect(env.scheduler.pendingSteps == 1)

        #expect(try await coordinator.retry(ready.id).state == .queued, "parts on the phone: no new copy")
        #expect(try await coordinator.send(ready.id).uploadID == uploadID, "the same upload, resumed")
        #expect(await env.regia.openCalls.count == 2)
        await env.drive(transport)  // runs the stale timed retry too
        #expect(try await item(coordinator, ready.id).state == .delivered)
        #expect(await env.regia.openCalls.count == 2, "the timed retry found nothing to do")
        #expect(await env.regia.assembled(uploadID) == data)
    }

    @Test("the regia's join ran out of disk (failed, disk_full): «disco della regia pieno», by itself back to «da preparare», then a new upload")
    func joinDiskFull() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        await env.regia.set(failVerification: true)
        await env.regia.set(verificationFailure: .diskFull)
        let data = testBytes(count: fileSize)
        let ready = try await prepared(env, coordinator, data: data)
        let first = try #require(try await coordinator.send(ready.id).uploadID)
        await transport.deliverAll()
        var now = try await item(coordinator, ready.id)
        for _ in 0..<10 where now.state != .stopped {
            #expect(await env.scheduler.runNext())
            now = try await item(coordinator, ready.id)
        }
        #expect(now.state == .stopped && now.stopReason == .regiaDiskFull)
        #expect(now.stopReason?.clearsByItself == true)
        #expect(now.stopText == StopReason.regiaDiskFull.label)
        #expect(now.uploadID == nil && now.eventID == nil, "a failed upload keeps nothing in its evening")
        #expect(env.staging.itemIDsOnDisk().isEmpty)
        #expect(env.secrets.keys.isEmpty)
        #expect(env.scheduler.waits == [.seconds(30)])

        // The timed retry: the parts are gone (confirmed ones were deleted), so a new copy.
        await env.regia.set(failVerification: false)
        #expect(await env.scheduler.runNext())
        #expect(try await item(coordinator, ready.id).state == .toPrepare)
        #expect(await env.regia.openCalls.count == 1, "no POST before the parts exist")
        // The next pass copies the video again and opens a NEW upload (the failed one is over).
        _ = try await coordinator.prepare(ready.id, from: MemoryChunkSource(data: data))
        let second = try #require(try await coordinator.send(ready.id).uploadID)
        #expect(second != first)
        await env.drive(transport)
        now = try await item(coordinator, ready.id)
        #expect(now.state == .delivered)
        #expect(await env.regia.assembled(second) == data)
    }

    @Test("the upload token is no longer valid: the upload is reopened (new token) and resumed")
    func uploadTokenInvalid() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let data = testBytes(count: fileSize)
        let ready = try await prepared(env, coordinator, data: data)
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        await transport.deliver(uploadID, 0)
        await env.settle()
        await env.regia.forgetTokens(uploadID)
        await transport.deliver(uploadID, 1)  // refused: token_invalid
        await env.settle()
        #expect(await env.regia.openCalls.count == 2)
        #expect(env.scheduler.waits == [env.configuration.retryDelay], "the reopening is a delayed step")
        #expect(try await item(coordinator, ready.id).state == .sending)
        await env.drive(transport)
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
        await env.settle()
        #expect(try await item(coordinator, a.id).stopReason == .pairingLost)
        #expect(try await item(coordinator, b.id).stopReason == .pairingLost)
        #expect(try await item(coordinator, a.id).stopCode == .deviceRevoked)
        #expect(try await item(coordinator, b.id).stopCode == .deviceRevoked)
        #expect(await transport.pending().isEmpty)
        #expect(env.secrets.keys.isEmpty, "revocation ends every upload token: none is kept")
    }

    @Test("the regia's whole-file check fails: stopped, the next try is a new upload with new parts")
    func wholeFileCheckFails() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        await env.regia.set(failVerification: true)
        let data = testBytes(count: fileSize)
        let ready = try await prepared(env, coordinator, data: data)
        let first = try #require(try await coordinator.send(ready.id).uploadID)
        await env.drive(transport)
        var now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped && now.stopReason == .uploadFailed)
        #expect(now.stopText?.contains("checksum_mismatch") == true)
        #expect(now.stopCode == .checksumMismatch)
        #expect(env.staging.itemIDsOnDisk().isEmpty)
        #expect(env.secrets.keys.isEmpty)
        #expect(now.uploadID == nil && now.eventID == nil, "a failed upload keeps nothing in its evening")

        await env.regia.set(failVerification: false)
        now = try await coordinator.retry(ready.id)
        #expect(now.state == .toPrepare)
        _ = try await coordinator.prepare(ready.id, from: MemoryChunkSource(data: data))
        let second = try #require(try await coordinator.send(ready.id).uploadID)
        #expect(second != first)
        await env.drive(transport)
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
        await env.settle()
        let now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped && now.stopReason == .cancelledByRegia)
        #expect(env.staging.itemIDsOnDisk().isEmpty)
        #expect(now.uploadID == nil && now.eventID == nil, "a closed upload keeps nothing in its evening")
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
        await coordinator.handle(
            PartEvent(itemID: ready.id, epoch: 1, uploadID: uploadID, index: 0, result: .failure(.transport(.timedOut))))
        #expect(try await item(coordinator, ready.id).state == .cancelled)
    }

    @Test("cancel of a video the regia already delivered: it stays «consegnato»")
    func cancelTooLate() async throws {
        var env = TestEnvironment()
        env.configuration.maxStatusPolls = 0
        let (coordinator, transport) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: fileSize))
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        await env.drive(transport)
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
        await env.settle()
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
        await env.settle()
        // The first refusal reopens; the others are of the opening before
        // (older epoch, item already back «in coda») and change nothing.
        #expect(await env.regia.openCalls.count == 2, "the first open, then one reopen for the whole wave")
        #expect(try await item(coordinator, ready.id).state == .sending)
        #expect(Set(await transport.pending().map(\.index)) == [0, 1, 2], "every part queued again, with the new token")
        await env.drive(transport)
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
        await env.drive(transport)
        try await coordinator.runOnce { item in snapshot[item.recordingID].map { MemoryChunkSource(data: $0) } }
        await env.drive(transport)
        #expect(try await states() == [.delivered, .delivered, .delivered])
    }

    @Test("a video stopped «spazio insufficiente» with its parts kept counts toward the videos holding parts")
    func keptPartsCount() async throws {
        let env = TestEnvironment()
        let (first, _) = try await env.launch()
        let data = testBytes(count: fileSize)
        let held = try await first.enqueue(env.video(recording: "pk1-held", size: Int64(fileSize)))
        let cut = MemoryChunkSource(data: data, chunkSize: Int(mib), failAfter: (Int(9 * mib), .cancelled))
        #expect(try await first.prepare(held.id, from: cut).state == .toPrepare)
        var tight = env
        tight.freeSpace = FixedFreeSpace(bytes: SpaceCheck.margin)
        let (second, _) = try await tight.launch()
        let stopped = try await second.prepare(held.id, from: MemoryChunkSource(data: data))
        #expect(stopped.stopReason == .phoneSpaceLow && env.staging.bytesUsed(for: held.id) > 0)

        var one = env
        one.configuration.maxItemsWithParts = 1
        let (third, _) = try await one.launch()
        let other = try await third.enqueue(env.video(recording: "pk1-other", size: Int64(fileSize)))
        try await third.runOnce { _ in MemoryChunkSource(data: data) }
        #expect(try await item(third, other.id).state == .toPrepare, "the kept parts take the only place")

        // Its parts gone, it holds no place any more.
        env.staging.removeAll(for: held.id)
        try await third.runOnce { _ in MemoryChunkSource(data: data) }
        #expect(try await item(third, other.id).state != .toPrepare)
    }

    // MARK: - Mapping

    // MARK: - Concurrency and cleanup

    @Test("resumeAfterLaunch while a preparation runs in this process: left alone, never written twice")
    func resumeLeavesARunningPreparationAlone() async throws {
        let env = TestEnvironment()
        let (coordinator, _) = try await env.launch()
        let data = testBytes(count: fileSize)
        let queued = try await coordinator.enqueue(env.video(recording: "pk1-recording-a", size: Int64(data.count)))
        let source = GatedChunkSource(data: data)
        let preparing = Task { try await coordinator.prepare(queued.id, from: source) }
        await source.reached.wait()
        #expect(try await item(coordinator, queued.id).state == .preparing)

        try await coordinator.resumeAfterLaunch()  // e.g. the app back in the foreground
        await env.settle()
        #expect(try await item(coordinator, queued.id).state == .preparing)
        #expect(FileManager.default.fileExists(atPath: env.staging.directory(for: queued.id).path))

        source.release.open()
        let ready = try await preparing.value
        #expect(ready.state == .queued)
        #expect(ready.sha256 == sha256Hex(data))
        #expect(env.staging.existingParts(for: queued.id) == [0, 1, 2])
    }

    @Test("two sends of the same item at once: one POST /uploads, no error")
    func concurrentSendsOpenOnce() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: fileSize))
        let hold = (reached: Gate(), release: Gate())
        await env.regia.set(openHold: hold)
        let first = Task { try await coordinator.send(ready.id) }
        await hold.reached.wait()  // the first POST /uploads is in flight
        let second = Task { try await coordinator.send(ready.id) }
        hold.release.open()
        #expect(try await first.value.state == .sending)
        #expect(try await second.value.state == .sending, "the second finds the upload open")
        #expect(await env.regia.openCalls.count == 1)
        #expect(await transport.startCalls == [[0, 1, 2]])
        #expect(try await item(coordinator, ready.id).state == .sending)
    }

    @Test("runOnce and retryWaiting: one item's error never stops the others")
    func oneBadItemDoesNotStopThePass() async throws {
        let env = TestEnvironment()
        let (coordinator, _) = try await env.launch()
        // Older items first: the broken one is met first in both passes.
        let broken = try await prepared(env, coordinator, data: testBytes(count: 9_000_000, seed: 5), recording: "pk1-x")
        let good = try await prepared(env, coordinator, data: testBytes(count: 9_000_000, seed: 6), recording: "pk1-y")
        var damage = TransferPatch()
        damage.sha256 = .some(nil)  // `send` refuses an item without its hash
        _ = try await coordinator.store.update(broken.id, damage)

        try await coordinator.runOnce { _ in nil }
        #expect(try await item(coordinator, broken.id).state == .queued)
        #expect(try await item(coordinator, good.id).state == .sending)

        let late = try await prepared(env, coordinator, data: testBytes(count: 9_000_000, seed: 7), recording: "pk1-z")
        _ = try await coordinator.store.update(broken.id, event: .stop(.regiaUnreachable))
        _ = try await coordinator.store.update(late.id, event: .stop(.regiaUnreachable))
        try await coordinator.retryWaiting()
        await env.settle()
        #expect(try await item(coordinator, late.id).state == .sending)
    }

    @Test("«già ricevuto» on a reopen with another upload id: the old upload token is deleted")
    func alreadyReceivedOnReopenRemovesTheToken() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let data = testBytes(count: fileSize)
        let ready = try await prepared(env, coordinator, data: data)
        let old = try #require(try await coordinator.send(ready.id).uploadID)
        #expect(env.secrets.keys == ["upload-token." + old])
        // The regia lost `old` and meanwhile got the same recording delivered
        // as another upload (e.g. from the copy of a previous attempt).
        await env.regia.drop(old)
        let other = await env.regia.makeID()
        await env.regia.seed(
            FakeRegia.Upload(
                id: other, recordingID: "pk1-recording-a", size: Int64(data.count), sha256: sha256Hex(data),
                partSize: 8 * mib, partCount: 3, status: .delivered))
        await transport.dropEverything()
        _ = try await coordinator.store.update(ready.id, event: .stop(.regiaUnreachable))

        try await coordinator.retryWaiting()
        await env.settle()
        let now = try await item(coordinator, ready.id)
        #expect(now.state == .delivered && now.alreadyReceived)
        #expect(now.uploadID == other && other != old)
        #expect(env.secrets.keys.isEmpty, "the old upload's token is gone too")
    }

    @Test("launch sweep: tokens of uploads no live item holds are deleted, the others kept")
    func launchSweepsTokens() async throws {
        let env = TestEnvironment()
        let held: String
        let finished: String
        do {
            let (coordinator, transport) = try await env.launch()
            let a = try await prepared(env, coordinator, data: testBytes(count: fileSize))
            held = try #require(try await coordinator.send(a.id).uploadID)
            let b = try await prepared(env, coordinator, data: testBytes(count: 9_000_000, seed: 3), recording: "pk1-b")
            finished = try #require(try await coordinator.send(b.id).uploadID)
            for part in await transport.pending() where part.uploadID == finished {
                await transport.deliver(finished, part.index)
                await env.settle()
            }
            #expect(try await item(coordinator, b.id).state == .delivered)
            await transport.dropEverything()
        }
        // A crash between saving «consegnato» and deleting the token, and a
        // token of an upload no item knows.
        try env.secrets.set("x", for: "upload-token." + finished)
        try env.secrets.set("x", for: "upload-token.zzzzzzzzzzzzzzzzzzzzzz")
        try env.secrets.set("x", for: "session")
        let (coordinator, _) = try await env.launch()
        try await coordinator.resumeAfterLaunch()
        await env.settle()
        #expect(env.secrets.keys == ["upload-token." + held, "session"])
    }

    @Test("cancelled while the upload was opening: no token kept, the regia's upload cancelled too")
    func cancelDuringOpen() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: fileSize))
        let hold = (reached: Gate(), release: Gate())
        await env.regia.set(openHold: hold)
        let sending = Task { try await coordinator.send(ready.id) }
        await hold.reached.wait()
        // The cancel waits for the opening in flight, then runs right after it.
        let cancelling = Task { try await coordinator.cancel(ready.id) }
        await waitUntil { await coordinator.cancelsWaitingCount(ready.id) == 1 }  // queued behind the opening
        hold.release.open()
        _ = try await sending.value
        #expect(try await cancelling.value.state == .cancelled)
        await env.settle()
        #expect(env.secrets.keys.isEmpty, "the token of the upload opened meanwhile is never saved")
        #expect(await transport.startCalls.isEmpty, "nothing of it started")
        let opened = try #require(await env.regia.upload(recordingID: "pk1-recording-a"))
        #expect(opened.status == .cancelled, "the upload opened meanwhile is cancelled on the regia")
        #expect(await env.regia.cancelCalls == 1)
        #expect(try await item(coordinator, ready.id).uploadID == nil, "an ended item names no upload")
    }

    @Test("a part event arriving while a status check is in flight waits for it: one change at a time")
    func eventWaitsForTheStatusCheck() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: fileSize))
        let old = try #require(try await coordinator.send(ready.id).uploadID)
        let lateEvent = try #require(await transport.pending().first)
        await env.regia.cancelFromRegia(old)
        let hold = (reached: Gate(), release: Gate())
        await env.regia.set(statusHold: hold)
        let poll = Task {
            await coordinator.refresh(ready.id)
            await env.settle()
        }
        await hold.reached.wait()  // «cancelled» is on its way
        // Meanwhile a part's answer says the upload is gone (it would reopen).
        let event = Task {
            await transport.inject(partEvent(lateEvent, .failure(.api(ContractFixtures.error(.uploadNotFound)))))
        }
        await waitUntil { await coordinator.laneWaiters(ready.id) == 1 }
        #expect(try await item(coordinator, ready.id).state == .sending, "the event waits for the check")
        hold.release.open()
        await poll.value
        await event.value
        await env.settle()
        let now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped && now.stopReason == .cancelledByRegia, "the check's answer applied first")
        #expect(await env.regia.openCalls.count == 1, "the event after it changed nothing")
        #expect(env.staging.itemIDsOnDisk().isEmpty)
    }

    @Test("a bound item whose POST /uploads answers event_changed: «serata cambiata», no POST in the new evening")
    func boundItemOpenAnswersEventChanged() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let ready = try await prepared(env, coordinator, data: testBytes(count: fileSize))
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        await transport.deliver(uploadID, 0)
        await env.settle()
        for _ in 0..<env.configuration.maxPartAttempts {
            await transport.fail(uploadID, 1, with: .transport(.notConnectedToInternet))
            await env.settle()
        }
        await transport.deliver(uploadID, 2)  // the last part travelling ends
        #expect(try await item(coordinator, ready.id).stopReason == .regiaUnreachable)

        await env.regia.set(eveningOnNextOpen: "evt_2")  // switched just as the POST arrives
        try await coordinator.retryWaiting()
        await env.settle()
        let now = try await item(coordinator, ready.id)
        #expect(now.state == .stopped && now.stopReason == .eventChanged)
        #expect(now.uploadID == uploadID && now.eventID == "evt_1" && now.confirmedParts == [0, 2])
        #expect(await env.regia.openCalls.map(\.eventID) == ["evt_1", "evt_1"], "never a POST into evt_2")
        #expect(env.staging.existingParts(for: ready.id) == [1])
    }

    @Test("a reopening restarts the missing parts with the new token; the earlier token works until the end")
    func reopenRestartsPartsEarlierTokenValid() async throws {
        let env = TestEnvironment()
        let (coordinator, transport) = try await env.launch()
        let data = testBytes(count: fileSize)
        let ready = try await prepared(env, coordinator, data: data)
        let uploadID = try #require(try await coordinator.send(ready.id).uploadID)
        let firstToken = try #require(await env.regia.upload(uploadID)?.tokens.first)
        // The phone loses the token: the next status check reopens (new token).
        try env.secrets.delete("upload-token." + uploadID)
        await coordinator.refresh(ready.id)
        await env.settle()
        #expect(await env.regia.openCalls.count == 2)
        let tokens = try #require(await env.regia.upload(uploadID)?.tokens)
        #expect(tokens.count == 2)
        let newToken = try #require(tokens.subtracting([firstToken]).first)
        #expect(env.secrets.keys == ["upload-token." + uploadID])
        #expect(try env.secrets.string(for: "upload-token." + uploadID) == newToken)
        // Nothing of the earlier opening is left travelling: every missing
        // part starts again, with the new token and the new epoch.
        #expect(await transport.startCalls == [[0, 1, 2], [0, 1, 2]])
        #expect(await transport.pending().allSatisfy { $0.epoch == 2 })

        // PROTOCOL.md § 8: the regia still takes the earlier token until the
        // upload ends (a background task of before the reopening).
        let part = try #require(await transport.pending().first { $0.index == 0 })
        let early = await env.regia.receivePart(
            uploadID: uploadID, index: 0, token: firstToken, body: try Data(contentsOf: part.fileURL),
            sha256: part.sha256)
        guard case .success = early else {
            Issue.record("the earlier token was refused: \(early)")
            return
        }
        await env.drive(transport)
        #expect(try await item(coordinator, ready.id).state == .delivered)
        #expect(await env.regia.assembled(uploadID) == data)
        let late = await env.regia.receivePart(
            uploadID: uploadID, index: 0, token: firstToken, body: Data(), sha256: "")
        #expect(late == .failure(.api(ContractFixtures.error(.uploadClosed))))
    }

    @Test("error → stop reason: unknown codes follow their HTTP status")
    func mapping() {
        #expect(UploadRules.stopReason(for: .api(APIError(httpStatus: 503, code: .unknown("busy"), message: "x"))) == .regiaNotReady)
        #expect(UploadRules.stopReason(for: .api(APIError(httpStatus: 418, code: .unknown("teapot"), message: "x"))) == .refused)
        #expect(UploadRules.stopReason(for: .api(ContractFixtures.error(.eventChanged))) == .eventChanged)
        #expect(UploadRules.stopReason(for: .api(ContractFixtures.error(.sessionExpired))) == .regiaNotReady)
        #expect(UploadRules.stopReason(for: .api(ContractFixtures.error(.serverBusy))) == .regiaNotReady)
        #expect(UploadRules.stopReason(for: .api(ContractFixtures.error(.requestTimeout))) == .regiaUnreachable)
        #expect(UploadRules.stopReason(for: .api(ContractFixtures.error(.requestTooLarge))) == .refused)
        #expect(UploadRules.stopReason(for: .api(ContractFixtures.error(.diskFull))) == .regiaDiskFull)
        #expect(UploadRules.stopReason(for: .api(ContractFixtures.error(.notAssigned))) == .notAssigned)
        #expect(UploadRules.stopReason(for: .invalidResponse(httpStatus: 200)) == .refused)
        #expect(UploadRules.refusal(originalName: "A.MOV", size: nil) == nil)
        #expect(UploadRules.refusal(originalName: "a.Mp4", size: 1) == nil)
        #expect(UploadRules.refusal(originalName: "noext", size: 1) == .formatNotAllowed)
    }
}
