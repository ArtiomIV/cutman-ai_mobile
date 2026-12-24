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

    /// Written by the encoder of 24/12 (55e96a3), one per kind of copy. Never
    /// edit: a later version must go on reading them.
    private static let golden: [(json: String, gallery: StoredRecording.GalleryCopy, state: StoredRecording.State)] = [
        (
            #"{"startedAt":819754205.25,"gallery":{"off":{}},"id":"2FC8F304-9F89-4DE3-B12F-E6E0403F3470","originalName":"CUT_20261223_213005.MOV","state":"finished","delivered":false}"#,
            .off, .finished
        ),
        (
            #"{"startedAt":819754205.25,"gallery":{"wanted":{}},"id":"2FC8F304-9F89-4DE3-B12F-E6E0403F3471","originalName":"CUT_20261223_213005.MOV","state":"recording","delivered":false}"#,
            .wanted, .recording
        ),
        (
            #"{"originalName":"CUT_20261223_213005.MOV","delivered":false,"id":"2FC8F304-9F89-4DE3-B12F-E6E0403F3472","state":"finished","startedAt":819754205.25,"gallery":{"started":{"localIdentifier":"A\/L0"}}}"#,
            .started(localIdentifier: "A/L0"), .finished
        ),
        (
            #"{"originalName":"CUT_20261223_213005.MOV","delivered":true,"id":"2FC8F304-9F89-4DE3-B12F-E6E0403F3473","state":"finished","startedAt":819754205.25,"gallery":{"saved":{"localIdentifier":"B\/L0"}}}"#,
            .saved(localIdentifier: "B/L0"), .finished
        ),
        (
            #"{"originalName":"CUT_20261223_213005.MOV","delivered":false,"id":"2FC8F304-9F89-4DE3-B12F-E6E0403F3474","state":"broken","startedAt":819754205.25,"gallery":{"failed":{}}}"#,
            .failed, .broken
        ),
    ]

    @Test func todaysRecordingsAreRead() throws {
        for (index, saved) in Self.golden.enumerated() {
            let item = try JSONDecoder().decode(StoredRecording.self, from: Data(saved.json.utf8))
            #expect(item.id.uuidString == "2FC8F304-9F89-4DE3-B12F-E6E0403F347\(index)")
            #expect(item.originalName == "CUT_20261223_213005.MOV")
            #expect(item.startedAt == Date(timeIntervalSince1970: 1_798_061_405.25))
            #expect(item.gallery == saved.gallery && item.state == saved.state && item.delivered == (index == 3))
            #expect(try JSONDecoder().decode(StoredRecording.self, from: JSONEncoder().encode(item)) == item)
        }
    }

    /// Another version's file: the recording is there, and nothing in it lets
    /// the app delete the movie or send it twice.
    @Test(arguments: ["originalName", "startedAt", "state", "gallery", "delivered"], [nil, "later"] as [String?])
    func aStrangeFieldNeverHidesNorDeletes(_ key: String, _ strange: String?) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // Delivered and with no copy wanted: as it is, the movie may go.
        var raw = try #require(
            try JSONSerialization.jsonObject(with: Data(Self.golden[0].json.utf8)) as? [String: Any])
        raw["delivered"] = true
        raw[key] = strange.map { ["\($0)": 1] }
        raw["added"] = "by a later version"
        let id = try #require(UUID(uuidString: "2FC8F304-9F89-4DE3-B12F-E6E0403F3470"))
        try JSONSerialization.data(withJSONObject: raw).write(to: root.appendingPathComponent("\(id.uuidString).json"))
        try Data([1]).write(to: root.appendingPathComponent("\(id.uuidString).mov"))
        let store = try RecordingStore(root: root)
        let item = try #require(store.recording(id))
        #expect(item.state != .recording, "it would be judged and handed over again")
        if ["state", "gallery", "delivered"].contains(key) {
            #expect(!store.freeIfSafe(id))
            #expect(store.hasMovie(id))
        }
    }
}
