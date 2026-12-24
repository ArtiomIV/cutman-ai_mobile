import CutmanProtocol
import CutmanTransfer
import Foundation
import Testing

@testable import CutmanAppModel

/// Counts what reaches the transport (the queue's own tests cover the rest).
private actor SpyTransport: PartTransport {
    private(set) var travelling: Set<Int> = []
    func attach(_ sink: any PartEventSink) {}
    func start(_ parts: [PartUpload], token: Secret) { travelling.formUnion(parts.map(\.index)) }
    func inFlight(uploadID: String) -> Set<Int> { travelling }
    func cancel(uploadID: String) { travelling = [] }
    func invalidate() {}
}

/// The phone is hot while the camera works (T16.18): the queue waits.
@MainActor
@Suite("Heat pause: the queue waits", .serialized, .timeLimit(.minutes(1)))
struct HeatPauseTests {
    private let fast = LoopTiming(
        reload: .seconds(60), run: .milliseconds(10), check: .seconds(60), retry: .seconds(60))

    private func waitUntil(_ condition: @MainActor () async -> Bool) async throws {
        for _ in 0..<300 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("condition never became true")
    }

    private func passes(_ h: Harness) async -> Int { await h.engine.calls.filter { $0 == "runOnce" }.count }

    @Test("the pass running is cut short, no other starts; on resume one does, soon")
    func cutsAndResumes() async throws {
        let h = try Harness()
        try h.savePairing()
        await h.engine.set(runUntilCancelled: true)
        let model = h.model()
        await model.start(loop: true, timing: fast)
        defer { model.stop() }
        try await waitUntil { await h.engine.calls.contains("runOnce") }
        await model.setSendingPausedForHeat(true)
        #expect(model.isSendingPausedForHeat)
        try await waitUntil { await h.engine.calls.contains("runOnce cancelled") }
        let before = await passes(h)
        await model.backgroundWake()
        try await Task.sleep(for: .milliseconds(100))
        #expect(await passes(h) == before)
        await h.engine.set(runUntilCancelled: false)
        await model.setSendingPausedForHeat(false)
        #expect(!model.isSendingPausedForHeat)
        try await waitUntil { await h.engine.calls.filter { $0 == "runOnce" }.count > before }
    }

    @Test("resumed while the cut pass is still ending: a pass follows it, not lost")
    func resumeWaitsForTheCutPass() async throws {
        let h = try Harness()
        try h.savePairing()
        let gate = TestGate()
        await h.engine.set(runGate: gate)
        let model = h.model()
        // One pass only from the loop: what follows is the resume's own.
        await model.start(
            loop: true,
            timing: LoopTiming(reload: .seconds(60), run: .milliseconds(300), check: .seconds(60), retry: .seconds(60)))
        try await waitUntil { await gate.reached }
        model.stop()
        await model.setSendingPausedForHeat(true)
        await model.setSendingPausedForHeat(false)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await passes(h) == 1, "the queue would refuse a second one now")
        await gate.open()
        try await waitUntil { await h.engine.calls.filter { $0 == "runOnce" }.count == 2 }
    }

    @Test("the background always ends the pause, and none starts there")
    func backgroundReleases() async throws {
        let h = try Harness()
        try h.savePairing()
        let spy = SpyTransport()
        let deps = h.dependencies()
        let wrapped = deps.sendingPause.wrap(spy)
        let model = AppModel(dependencies: deps)
        await model.start(loop: false)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data([1]).write(to: file)
        await wrapped.start(
            [PartUpload(itemID: UUID(), epoch: 1, uploadID: "U", index: 0, fileURL: file, length: 1, sha256: "x")],
            token: Secret("t"))
        await model.setSendingPausedForHeat(true)
        #expect(await spy.travelling.isEmpty)
        model.setActive(false)
        #expect(!model.isSendingPausedForHeat)
        await model.backgroundWake()
        defer { model.stop() }
        #expect(await spy.travelling == [0], "back with iOS before the wake ends")
        #expect(await passes(h) == 1)
        // The camera's last word, late.
        await model.setSendingPausedForHeat(true)
        #expect(!model.isSendingPausedForHeat)
        #expect(await spy.travelling == [0])
    }

    @Test("quick changes: the transports end as the last one said", arguments: [true, false])
    func quickChanges(last: Bool) async throws {
        let h = try Harness()
        let spy = SpyTransport()
        let deps = h.dependencies()
        let wrapped = deps.sendingPause.wrap(spy)
        let model = AppModel(dependencies: deps)
        for paused in [true, false, true, false, last] { Task { await model.setSendingPausedForHeat(paused) } }
        await Task.yield()
        await model.setSendingPausedForHeat(last)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data([1]).write(to: file)
        await wrapped.start(
            [PartUpload(itemID: UUID(), epoch: 1, uploadID: "U", index: 0, fileURL: file, length: 1, sha256: "x")],
            token: Secret("t"))
        #expect(await spy.travelling.isEmpty == last)
    }
}
