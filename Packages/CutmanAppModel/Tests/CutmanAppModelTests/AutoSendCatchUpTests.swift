import CutmanTransfer
import Foundation
import Testing

@testable import CutmanAppModel

/// «Invio automatico» when the app was not watching (T16.13): every wake
/// looks at the library whole and queues what was recorded meanwhile.
@MainActor
@Suite("Invio automatico: the catch-up at every wake", .serialized, .timeLimit(.minutes(1)))
struct AutoSendCatchUpTests {
    let since = Date(timeIntervalSince1970: 1_800_000_000)

    /// An hour into the evening.
    private func harness(_ access: LibraryAccess = .full) throws -> Harness {
        var h = try Harness(access: access)
        let now = since.addingTimeInterval(3600)
        h.now = { now }
        return h
    }

    private func waitUntil(_ condition: @MainActor () async -> Bool) async throws {
        for _ in 0..<300 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("condition never became true")
    }

    private func video(_ id: String, at offset: TimeInterval?) -> NewTransfer {
        NewTransfer(
            recordingID: "pk1-" + id, assetID: id, originalName: "IMG_\(id).MOV",
            creationDate: offset.map { since.addingTimeInterval($0) }, expectedSize: 10, automatic: true)
    }

    @Test("recorded while suspended or killed: queued once; older, undated or taken out: never")
    func catchUp() async throws {
        let h = try harness()
        try h.savePairing()
        h.leaveAutoSendOn(since: since)
        h.prefs.dismissedRecordings = ["pk1-gone"]
        for new in [
            video("old", at: -1), video("first", at: 0), video("later", at: 20), video("nodate", at: nil),
            video("gone", at: 30),
        ] {
            h.videos.save(new)
        }
        let model = h.model()
        await model.start(loop: false)
        #expect(await model.catchUpRecordings() == 2)
        #expect(Set(model.items.map(\.recordingID)) == ["pk1-first", "pk1-later"])
        #expect(await model.catchUpRecordings() == 0, "a second wake finds nothing new")
        h.videos.record(video("first", at: 0))  // the watcher sees it too
        try await Task.sleep(for: .milliseconds(150))
        #expect(try await h.seeds.store.items().count == 2, "never twice in the queue")
        #expect(model.items.allSatisfy { $0.automatic })
    }

    @Test("«Invio automatico» off, or without full access: the catch-up queues nothing")
    func catchUpNeedsTheSwitchAndFullAccess() async throws {
        let off = try harness()
        off.videos.save(video("a", at: 5))
        let offModel = off.model()
        await offModel.start(loop: false)
        #expect(await offModel.catchUpRecordings() == 0)
        #expect(off.videos.looks == 0, "the library is not even looked at")

        let limited = try harness(.limited)
        limited.leaveAutoSendOn(since: since)
        limited.videos.save(video("a", at: 5))
        let limitedModel = limited.model()
        await limitedModel.start(loop: false)
        #expect(await limitedModel.catchUpRecordings() == 0)
        #expect(limitedModel.items.isEmpty)
    }

    @Test("a background wake: the queue opens, the new recording is queued, one pass of the queue, then the uploads in flight are followed")
    func backgroundWake() async throws {
        let h = try harness()
        try h.savePairing()
        h.leaveAutoSendOn(since: since)
        h.videos.save(video("night", at: 60))
        let model = h.model()
        model.setActive(false)
        await model.backgroundWake()
        defer { model.stop() }
        let calls = await h.engine.calls
        let start = try #require(calls.firstIndex(of: "start"), "\(calls)")
        let enqueue = try #require(calls.firstIndex(of: "enqueue"), "\(calls)")
        let retry = try #require(calls.firstIndex(of: "retryWaiting"), "\(calls)")
        let run = try #require(calls.firstIndex(of: "runOnce"), "\(calls)")
        let sending = try #require(calls.firstIndex(of: "catchUpSending"), "\(calls)")
        #expect(start < enqueue && enqueue < retry && retry < run && run < sending, "\(calls)")
        #expect(model.items.map(\.recordingID) == ["pk1-night"])
        try await Task.sleep(for: .milliseconds(1300))
        #expect(await h.engine.calls.filter { $0 == "runOnce" }.count == 1, "the loops stay off in the background")
    }

    @Test("two wakes in a row: the second only runs the queue again")
    func secondWake() async throws {
        let h = try harness()
        try h.savePairing()
        h.leaveAutoSendOn(since: since)
        h.videos.save(video("one", at: 1))
        let model = h.model()
        model.setActive(false)
        await model.backgroundWake()
        defer { model.stop() }
        h.videos.save(video("two", at: 2))
        await model.backgroundWake()
        let calls = await h.engine.calls
        #expect(calls.filter { $0 == "start" }.count == 1, "the queue opens once: \(calls)")
        #expect(calls.filter { $0 == "enqueue" }.count == 2)
        #expect(calls.filter { $0 == "runOnce" }.count == 2)
        #expect(Set(model.items.map(\.recordingID)) == ["pk1-one", "pk1-two"])
    }

    @Test("back in the foreground: what was recorded meanwhile is queued")
    func foregroundCatchesUp() async throws {
        let h = try harness()
        try h.savePairing()
        h.leaveAutoSendOn(since: since)
        let model = h.model()
        await model.start(loop: false)
        model.setActive(false)
        h.videos.save(video("camera", at: 90))
        model.setActive(true)
        try await waitUntil { model.items.map(\.recordingID) == ["pk1-camera"] }
    }

    @Test("«Togli» while a catch-up runs: the video is never queued again (taken out is written first)")
    func removalRace() async throws {
        let h = try harness()
        try h.savePairing()
        h.leaveAutoSendOn(since: since)
        h.videos.save(video("race", at: 5))
        let model = h.model()
        await model.start(loop: false)
        #expect(await model.catchUpRecordings() == 1)
        let id = try #require(model.items.first).id
        let gate = TestGate()
        await h.engine.set(cancelGate: gate)
        let removal = Task { await model.perform(.remove, on: id) }
        try await waitUntil { await gate.reached }
        // The row is cancelled, not yet removed: a wake looks at the library now.
        #expect(await model.catchUpRecordings() == 0)
        await gate.open()
        await removal.value
        #expect(await model.catchUpRecordings() == 0)
        #expect(try await h.seeds.store.items().filter { $0.state != .cancelled }.isEmpty)
        #expect(h.prefs.dismissedRecordings.contains("pk1-race"))
    }

    @Test("a cancelled row left in the store counts as present for the catch-up")
    func cancelledRowCounts() async throws {
        let h = try harness()
        try h.savePairing()
        h.leaveAutoSendOn(since: since)
        let new = video("left", at: 5)
        let row = try await h.seeds.store.enqueue(new)
        _ = try await OfflineEngine(store: h.seeds.store, staging: h.staging).cancel(row.id)
        h.videos.save(new)
        let model = h.model()
        await model.start(loop: false)
        #expect(await model.catchUpRecordings() == 0)
    }

    @Test("«Scollega»: every video of the list is taken out for good, the catch-up brings none back")
    func unpairDismisses() async throws {
        let h = try harness()
        try h.savePairing()
        h.leaveAutoSendOn(since: since)
        h.videos.save(video("one", at: 5))
        h.videos.save(video("two", at: 6))
        let model = h.model()
        await model.start(loop: false)
        #expect(await model.catchUpRecordings() == 2)
        await model.unpair()
        #expect(Set(h.prefs.dismissedRecordings).isSuperset(of: ["pk1-one", "pk1-two"]))
        #expect(await model.catchUpRecordings() == 0)
    }

    @Test("two wakes at once (the session and a refresh): one runs, the other joins it")
    func wakesCoalesce() async throws {
        let h = try harness()
        try h.savePairing()
        let gate = TestGate()
        await h.engine.set(runGate: gate)
        let model = h.model()
        model.setActive(false)
        let first = Task { await model.backgroundWake() }
        try await waitUntil { await gate.reached }
        let second = Task { await model.backgroundWake() }
        try await Task.sleep(for: .milliseconds(50))
        await gate.open()
        await first.value
        await second.value
        defer { model.stop() }
        #expect(await h.engine.calls.filter { $0 == "runOnce" }.count == 1)
    }

    @Test("iOS ends the wake: the cancel reaches the pass (the preparation stops, keeping its parts), and the next wake runs anew")
    func expiryCancelsTheRun() async throws {
        let h = try harness()
        try h.savePairing()
        await h.engine.set(runUntilCancelled: true)
        let model = h.model()
        model.setActive(false)
        defer { model.stop() }
        let wake = Task { await model.backgroundWake() }
        try await waitUntil { await h.engine.calls.contains("runOnce") }
        wake.cancel()  // the refresh task's expiration handler
        await wake.value
        var calls = await h.engine.calls
        #expect(calls.contains("runOnce cancelled"), "\(calls)")
        #expect(!calls.contains("catchUpSending"), "a cancelled wake does not go on")

        await h.engine.set(runUntilCancelled: false)
        await model.backgroundWake()
        calls = await h.engine.calls
        #expect(calls.filter { $0 == "runOnce" }.count == 2, "a new run, never the cancelled one: \(calls)")
        #expect(calls.last == "catchUpSending")
    }

    @Test("a joiner cancelled cancels the shared run")
    func joinerCancelForwarded() async throws {
        let h = try harness()
        try h.savePairing()
        await h.engine.set(runUntilCancelled: true)
        let model = h.model()
        model.setActive(false)
        defer { model.stop() }
        let first = Task { await model.backgroundWake() }
        try await waitUntil { await h.engine.calls.contains("runOnce") }
        let second = Task { await model.backgroundWake() }
        try await Task.sleep(for: .milliseconds(30))
        second.cancel()
        await second.value
        await first.value
        #expect(await h.engine.calls.contains("runOnce cancelled"))
    }

    @Test("the catch-up keeps to what is left of iOS's grant, its floor included")
    func catchUpWithinTheGrant() async throws {
        let h = try harness()
        try h.savePairing()
        let model = h.model()
        model.setActive(false)
        defer { model.stop() }
        await model.backgroundWake(timeLeft: { .seconds(4) })
        #expect(await h.engine.catchUpLimits == [.seconds(2)], "4 s left, 2 kept free: under the 5 s floor")
        await model.backgroundWake(timeLeft: { .seconds(1) })
        #expect(await h.engine.catchUpLimits == [.seconds(2)], "no time left: no catch-up")
        await model.backgroundWake()
        let limits = await h.engine.catchUpLimits
        #expect(limits.count == 2 && limits[1] > .seconds(20), "no grant given: the wake's own budget")
    }

    @Test("a run older than any grant (its cancel never came) is not joined: cancelled, then a new run")
    func staleRunNotJoined() async throws {
        let h = try harness()
        try h.savePairing()
        let clock = TestClock(Date(timeIntervalSince1970: 2_000_000_000))
        var deps = h.dependencies()
        deps.now = { clock.now }
        await h.engine.set(runUntilCancelled: true)
        let model = AppModel(dependencies: deps)
        model.setActive(false)
        defer { model.stop() }
        let first = Task { await model.backgroundWake() }
        try await waitUntil { await h.engine.calls.contains("runOnce") }
        await h.engine.set(runUntilCancelled: false)
        // The app was suspended with the run in the middle; minutes later:
        clock.advance(AppModel.wakeStaleAfter + 1)
        await model.backgroundWake()
        let calls = await h.engine.calls
        #expect(calls.contains("runOnce cancelled"), "\(calls)")
        #expect(calls.filter { $0 == "runOnce" }.count == 2, "a new run: \(calls)")
        #expect(calls.last == "catchUpSending")
        await first.value
    }
}
