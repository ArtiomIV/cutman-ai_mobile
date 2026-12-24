import CutmanTransfer
import Foundation
import Testing

@testable import CutmanAppModel

final class FakeCamera: CameraRecordings, @unchecked Sendable {
    // @unchecked: every member is touched only under `lock`.
    private let lock = NSLock()
    private var ready: [NewTransfer]
    private let safe: Bool
    private var calls: [String] = []

    init(_ ready: [NewTransfer], safe: Bool = true) {
        self.ready = ready
        self.safe = safe
    }

    func add(_ new: NewTransfer) { lock.withLock { ready.append(new) } }
    var log: [String] { lock.withLock { calls } }
    func toSend() -> [NewTransfer] { lock.withLock { ready } }
    func secure(recordingID: String) async -> Bool {
        lock.withLock { calls.append("secure \(recordingID)") }
        return safe
    }
    func delivered(recordingID: String) { lock.withLock { calls.append("delivered \(recordingID)") } }
    func removed(recordingID: String, deletingVideo: Bool) {
        lock.withLock { calls.append("removed \(recordingID) \(deletingVideo)") }
    }
}

/// The camera's recordings in the queue (T16.18).
@MainActor
@Suite("Camera: recordings in the queue", .serialized, .timeLimit(.minutes(1)))
struct CameraQueueTests {
    private let video = NewTransfer(
        recordingID: "cam1-A", assetID: "cam:A", originalName: "CUT_1.MOV", creationDate: Date(), expectedSize: 10,
        automatic: true)

    private func model(_ h: Harness, _ camera: FakeCamera) -> AppModel {
        h.prefs.usesRegia = true
        h.leaveAutoSendOn(since: Date().addingTimeInterval(-60))
        var deps = h.dependencies()
        deps.camera = camera
        return AppModel(dependencies: deps)
    }

    @Test("queued without library access too, once")
    func queuedOnce() async throws {
        let h = try Harness(access: .denied)
        let model = model(h, FakeCamera([video]))
        await model.start(loop: false)
        #expect(model.items.map(\.recordingID) == ["cam1-A"])
        await model.catchUpRecordings()
        #expect(await model.queueCameraRecordings() == 0)
        #expect(model.items.count == 1)
    }

    @Test("taken out: it does not come back by itself")
    func removedStaysOut() async throws {
        let h = try Harness()
        let camera = FakeCamera([video])
        let model = model(h, camera)
        await model.start(loop: false)
        let id = try #require(model.items.first?.id)
        await model.requestRemove(id)
        #expect(model.pendingRemoval == nil)
        #expect(model.items.isEmpty)
        #expect(camera.log == ["secure cam1-A", "removed cam1-A false"])
        #expect(await model.queueCameraRecordings() == 0)
    }

    @Test("the only copy: nothing is touched until the user says yes")
    func onlyCopyAsks() async throws {
        let h = try Harness()
        let camera = FakeCamera([video], safe: false)
        let model = model(h, camera)
        await model.start(loop: false)
        let id = try #require(model.items.first?.id)
        await model.requestRemove(id)
        let question = try #require(model.pendingRemoval)
        #expect(question.deletesVideo)
        #expect(model.items.count == 1)
        #expect(camera.log == ["secure cam1-A"])
        await model.confirmRemoval(id, deletesVideo: question.deletesVideo)
        #expect(model.items.isEmpty)
        #expect(camera.log.last == "removed cam1-A true")
    }

    @Test("the regia confirmed it: the camera is told, never before")
    func deliveredIsTold() async throws {
        let h = try Harness()
        let camera = FakeCamera([video])
        let model = model(h, camera)
        await model.start(loop: false)
        #expect(!camera.log.contains("delivered cam1-A"))
        let id = try #require(model.items.first?.id)
        for event: TransferEvent in [.startPreparation, .prepared, .uploadOpened, .delivered] {
            try await h.seeds.store.update(id, event: event)
        }
        await model.reloadItems()
        #expect(camera.log == ["delivered cam1-A"])
    }

    @Test("a gallery video never talks to the camera")
    func galleryIsApart() async throws {
        let h = try Harness()
        let camera = FakeCamera([])
        let model = model(h, camera)
        await model.start(loop: false)
        _ = try await h.seeds.store.enqueue(
            NewTransfer(
                recordingID: "pk1-A", assetID: "A", originalName: "IMG.MOV", creationDate: nil, expectedSize: 10,
                automatic: false))
        await model.reloadItems()
        await model.requestRemove(try #require(model.items.first?.id))
        #expect(model.items.isEmpty)
        #expect(camera.log.isEmpty)
    }
}
