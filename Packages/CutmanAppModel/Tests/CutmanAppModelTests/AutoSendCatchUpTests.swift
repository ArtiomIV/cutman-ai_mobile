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
        let h = try Harness(access: .full)
        try h.savePairing()
        h.prefs.autoSendSince = since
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
        let off = try Harness(access: .full)
        off.videos.save(video("a", at: 5))
        let offModel = off.model()
        await offModel.start(loop: false)
        #expect(await offModel.catchUpRecordings() == 0)
        #expect(off.videos.looks == 0, "the library is not even looked at")

        let limited = try Harness(access: .limited)
        limited.prefs.autoSendSince = since
        limited.videos.save(video("a", at: 5))
        let limitedModel = limited.model()
        await limitedModel.start(loop: false)
        #expect(await limitedModel.catchUpRecordings() == 0)
        #expect(limitedModel.items.isEmpty)
    }

    @Test("a background wake: the queue opens, the new recording is queued, then one pass of the queue")
    func backgroundWake() async throws {
        let h = try Harness(access: .full)
        try h.savePairing()
        h.prefs.autoSendSince = since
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
        #expect(start < enqueue && enqueue < retry && retry < run, "\(calls)")
        #expect(model.items.map(\.recordingID) == ["pk1-night"])
        try await Task.sleep(for: .milliseconds(1300))
        #expect(await h.engine.calls.filter { $0 == "runOnce" }.count == 1, "the loops stay off in the background")
    }

    @Test("two wakes in a row: the second only runs the queue again")
    func secondWake() async throws {
        let h = try Harness(access: .full)
        try h.savePairing()
        h.prefs.autoSendSince = since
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
        let h = try Harness(access: .full)
        try h.savePairing()
        h.prefs.autoSendSince = since
        let model = h.model()
        await model.start(loop: false)
        model.setActive(false)
        h.videos.save(video("camera", at: 90))
        model.setActive(true)
        try await waitUntil { model.items.map(\.recordingID) == ["pk1-camera"] }
    }
}
