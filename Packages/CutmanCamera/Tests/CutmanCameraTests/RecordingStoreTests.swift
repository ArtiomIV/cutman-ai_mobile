import Foundation
import Testing

@testable import CutmanCamera

struct RecordingStoreTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("rec-\(UUID().uuidString)")
    private let date = Date(timeIntervalSince1970: 1_798_061_405)

    private func recorded(_ store: RecordingStore, gallery: Bool = true) throws -> StoredRecording {
        let item = try store.begin(at: date, galleryCopy: gallery)
        try Data([1, 2, 3]).write(to: store.movieURL(item.id))
        return item
    }

    @Test func nameAndIdentifiers() throws {
        let store = try RecordingStore(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let item = try store.begin(at: date, galleryCopy: true, timeZone: try #require(TimeZone(identifier: "UTC")))
        #expect(item.originalName == "CUT_20261223_213005.MOV")
        #expect(StoredRecording.id(assetID: item.assetID) == item.id)
        #expect(StoredRecording.id(recordingID: item.recordingID) == item.id)
        #expect(StoredRecording.id(assetID: "ABC/L0/001") == nil)
        #expect(item.recordingID.hasPrefix("cam1-") && item.recordingID.count <= 128)
    }

    @Test func aCrashIsRecoveredAtTheNextLaunch() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let before = try RecordingStore(root: root)
        let good = try recorded(before)
        let bad = try recorded(before)
        let empty = try before.begin(at: date, galleryCopy: true)
        // Still being written here: not a crash.
        #expect(await before.recover { _ in true }.isEmpty)

        let after = try RecordingStore(root: root)
        let badURL = after.movieURL(bad.id)
        let recovered = await after.recover { $0.lastPathComponent != badURL.lastPathComponent }
        #expect(recovered.map(\.id) == [good.id])
        #expect(after.recording(good.id)?.state == .finished)
        #expect(after.recording(bad.id)?.state == .broken)
        #expect(after.hasMovie(bad.id), "never deleted by the app")
        #expect(after.recording(empty.id) == nil)
        #expect(await after.recover { _ in true }.isEmpty)
    }

    @Test func theOriginalGoesOnlyWhenRegiaAndGalleryHaveIt() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try RecordingStore(root: root)
        let item = try recorded(store)
        try store.finish(item.id)
        try store.markDelivered(item.id)
        #expect(store.hasMovie(item.id), "the gallery copy is still missing")
        try store.setGallery(item.id, .failed)
        #expect(!store.freeIfSafe(item.id))
        try store.setGallery(item.id, .started(localIdentifier: "A/L0"))
        #expect(!store.freeIfSafe(item.id), "not confirmed yet")
        try store.setGallery(item.id, .saved(localIdentifier: "A/L0"))
        #expect(store.freeIfSafe(item.id))
        #expect(!store.hasMovie(item.id))
        // Recognised also at the next launch, with the movie gone.
        #expect(try RecordingStore(root: root).recording(copiedAs: "A/L0")?.id == item.id)

        let noCopy = try recorded(store, gallery: false)
        try store.finish(noCopy.id)
        #expect(!store.freeIfInGallery(noCopy.id))
        #expect(!store.freeIfSafe(noCopy.id), "the regia does not have it")
        try store.markDelivered(noCopy.id)
        #expect(!store.hasMovie(noCopy.id))
    }
}
