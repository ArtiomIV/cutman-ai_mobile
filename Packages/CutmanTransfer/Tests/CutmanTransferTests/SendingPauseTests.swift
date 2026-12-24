import CutmanProtocol
import Foundation
import Testing

@testable import CutmanTransfer

private let fileSize = Int(36 * mib) + 77

/// The phone is hot while the camera works (T16.18): what is being sent stops
/// at once and goes on later, with nothing lost nor sent twice.
@Suite("Heat pause: parts held and sent later", .timeLimit(.minutes(1)))
struct SendingPauseTests {
    private let env = TestEnvironment()
    private let pause = SendingPause()

    private func coordinator(_ transport: FakePartTransport) async throws -> TransferCoordinator {
        let store = TransferStore(modelContainer: try TransferStore.makeContainer(url: env.storeURL))
        let made = TransferCoordinator(
            store: store, server: env.regia, transport: pause.wrap(transport), staging: env.staging,
            tokens: UploadTokenVault(store: env.keychain), freeSpace: env.freeSpace, scheduler: env.scheduler,
            configuration: env.configuration)
        await made.attach()
        return made
    }

    private func sending(_ data: Data) async throws -> (TransferCoordinator, FakePartTransport, UUID, String) {
        let transport = FakePartTransport(regia: env.regia)
        let coordinator = try await coordinator(transport)
        let item = try await coordinator.enqueue(env.video(size: Int64(data.count)))
        _ = try await coordinator.prepare(item.id, from: MemoryChunkSource(data: data))
        let uploadID = try #require(try await coordinator.send(item.id).uploadID)
        return (coordinator, transport, item.id, uploadID)
    }

    @Test("in the middle of a video: the parts stop, then the same bytes arrive, none twice")
    func stopsAndGoesOn() async throws {
        let data = testBytes(count: fileSize)
        let (coordinator, transport, id, uploadID) = try await sending(data)
        #expect(await transport.startCalls == [[0, 1, 2, 3, 4]])
        await transport.deliver(uploadID, 0)

        await pause.set(true)
        #expect(await transport.pending().isEmpty, "nothing travels")
        // The queue sees them as on their way: it asks nothing, sends nothing.
        let asked = await env.regia.statusCalls
        await coordinator.followIdleSending()
        await coordinator.catchUpSending(within: .seconds(20))
        await env.settle()
        #expect(await env.regia.statusCalls == asked)
        #expect(await transport.startCalls.count == 1)

        await pause.set(false)
        #expect(await transport.startCalls == [[0, 1, 2, 3, 4], [1, 2, 3, 4]])
        await env.drive(transport)
        #expect(try await coordinator.store.item(id)?.state == .delivered)
        #expect(await env.regia.assembled(uploadID) == data)
        #expect(await transport.startCalls.count == 2)
    }

    @Test("opened while paused: the parts wait")
    func openedWhilePaused() async throws {
        await pause.set(true)
        let data = testBytes(count: fileSize)
        let (coordinator, transport, id, _) = try await sending(data)
        #expect(await transport.startCalls.isEmpty)
        await pause.set(false)
        await env.drive(transport)
        #expect(try await coordinator.store.item(id)?.state == .delivered)
    }

    @Test("«Togli» while paused: nothing of it goes later")
    func cancelledWhilePaused() async throws {
        let (coordinator, transport, id, _) = try await sending(testBytes(count: fileSize))
        await pause.set(true)
        #expect(try await coordinator.cancel(id).state == .cancelled)
        await pause.set(false)
        await env.settle()
        #expect(await transport.startCalls.count == 1)
        #expect(await transport.pending().isEmpty)
    }

    @Test("a new pairing while paused: the old parts never go, the new ones wait")
    func newPairingWhilePaused() async throws {
        let data = testBytes(count: fileSize)
        let (old, before, id, _) = try await sending(data)
        await pause.set(true)
        await old.shutdown()
        let after = FakePartTransport(regia: env.regia)
        let new = try await coordinator(after)
        try await new.resumeAfterLaunch()
        await env.settle()
        #expect(await after.startCalls.isEmpty)
        await pause.set(false)
        #expect(await before.startCalls.count == 1)
        await env.drive(after)
        #expect(try await new.store.item(id)?.state == .delivered)
    }

    @Test("quick changes: the last one wins, nothing stays held", arguments: [true, false])
    func quickChanges(endsPaused: Bool) async throws {
        let transport = FakePartTransport(regia: env.regia)
        let wrapped = pause.wrap(transport)
        let parts = try (0..<3).map { try part($0) }
        await wrapped.start(parts, token: Secret("t"))
        // The first pause is caught half-way through.
        let (reached, release) = (Gate(), Gate())
        await transport.set(inFlightHold: (reached, release))
        let first = Task { await pause.set(true) }
        await reached.wait()
        let second = Task { await pause.set(false) }
        await waitUntil { await (wrapped as? PausablePartTransport)?.pausedNow == false }
        let third = endsPaused ? Task { await pause.set(true) } : nil
        if endsPaused { await waitUntil { await (wrapped as? PausablePartTransport)?.pausedNow == true } }
        release.open()
        await first.value
        await second.value
        await third?.value
        #expect(await transport.pending().map(\.index) == (endsPaused ? [] : [0, 1, 2]))
        #expect(await wrapped.inFlight(uploadID: "U1") == [0, 1, 2])
        await pause.set(false)
        #expect(await transport.pending().map(\.index) == [0, 1, 2])
        #expect(await (wrapped as? PausablePartTransport)?.counts.held == 0)
    }

    @Test("many callers at once: every part is in one place at the end")
    func storm() async throws {
        let transport = FakePartTransport(regia: env.regia)
        let wrapped = pause.wrap(transport)
        let parts = try (0..<40).map { try part($0) }
        await withTaskGroup(of: Void.self) { group in
            for number in 0..<40 {
                group.addTask { await wrapped.start([parts[number]], token: Secret("t")) }
                group.addTask { await pause.set(number % 2 == 0) }
            }
        }
        await pause.set(true)
        #expect(await transport.pending().isEmpty)
        await pause.set(false)
        #expect(await transport.pending().map(\.index) == Array(0..<40))
        #expect(await (wrapped as? PausablePartTransport)?.counts.held == 0)
    }

    @Test("held parts keep the rules of a transport: one per opening, a newer one replaces")
    func openings() async throws {
        await pause.set(true)
        let transport = FakePartTransport(regia: env.regia)
        let wrapped = pause.wrap(transport)
        await wrapped.start([try part(0, epoch: 1)], token: Secret("one"))
        await wrapped.start([try part(0, epoch: 2)], token: Secret("two"))
        await wrapped.start([try part(0, epoch: 1)], token: Secret("one"))
        await pause.set(false)
        #expect(await transport.startCalls == [[0]])
        #expect(await transport.pending().map(\.epoch) == [2])
    }

    @Test("parts iOS kept from an earlier process are left alone; one that ended is not sent again")
    func notOurs() async throws {
        let transport = FakePartTransport(regia: env.regia)
        await transport.start([try part(0, upload: "EARLIER")], token: Secret("t"))
        let wrapped = pause.wrap(transport)
        let ended = try part(1)
        await wrapped.start([try part(0), ended], token: Secret("t"))
        await pause.set(true)
        #expect(await transport.pending().map(\.uploadID) == ["EARLIER"])
        // Confirmed in the moment of the pause: its file is gone.
        try FileManager.default.removeItem(at: ended.fileURL)
        await pause.set(false)
        #expect(await transport.startCalls.last == [0])
    }

    @Test("what ended is forgotten, with its token")
    func forgets() async throws {
        let transport = FakePartTransport(regia: env.regia)
        let wrapped = pause.wrap(transport)
        await wrapped.start([try part(0, upload: "A"), try part(1, upload: "A")], token: Secret("t"))
        await transport.dropEverything()
        await wrapped.start([try part(0, upload: "B")], token: Secret("t"))
        #expect(await (wrapped as? PausablePartTransport)?.counts.forwarded == 1)
    }

    @Test("the wrapper keeps its transport alive, the pause keeps neither")
    func lifetimes() async {
        weak var inner: FakePartTransport?
        var wrapped: (any PartTransport)?
        do {
            let transport = FakePartTransport(regia: env.regia)
            inner = transport
            wrapped = pause.wrap(transport)
        }
        #expect(inner != nil && pause.liveCount == 1)
        await wrapped?.cancel(uploadID: "U1")
        wrapped = nil
        #expect(inner == nil && pause.liveCount == 0)
        await pause.set(true)
    }

    private func part(_ index: Int, epoch: Int = 1, upload: String = "U1") throws -> PartUpload {
        let url = env.folder.url.appendingPathComponent("\(upload)-\(index)")
        try Data([1]).write(to: url)
        return PartUpload(
            itemID: UUID(), epoch: epoch, uploadID: upload, index: index, fileURL: url, length: 1, sha256: "x")
    }
}
