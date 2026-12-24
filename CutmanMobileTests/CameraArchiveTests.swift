import AVFoundation
import CutmanCamera
import CutmanLibrary
import CutmanTransfer
import Foundation
import Testing

@testable import CutmanMobile

/// One copy for each recording, over a false gallery (no permission needed).
@Suite("Camera recordings: one gallery copy")
struct CameraCopyTests {
    private final class Gallery: @unchecked Sendable {
        // @unchecked: every member is touched only under `lock`.
        private let lock = NSLock()
        private var videos: [String] = []
        private var allowed = true
        private var tried = 0
        var saved: [String] { lock.withLock { videos } }
        var tries: Int { lock.withLock { tried } }
        var isAllowed: Bool { get { lock.withLock { allowed } } set { lock.withLock { allowed = newValue } } }
        func has(_ id: String) -> Bool { lock.withLock { allowed && videos.contains(id) } }
        func add(_ willSave: @Sendable (String) -> Void) async throws -> String {
            let id: String? = lock.withLock {
                tried += 1
                return allowed ? "G\(tried)" : nil
            }
            guard let id else { throw GalleryWriter.Failure.notAllowed }
            willSave(id)
            try await Task.sleep(for: .milliseconds(150))
            lock.withLock { videos.append(id) }
            return id
        }
    }

    private func empty(_ gallery: Gallery) throws -> CameraArchive {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("copy-\(UUID().uuidString)")
        var archive = CameraArchive(store: try RecordingStore(root: root))
        archive.addToGallery = { _, _, _, willSave in try await gallery.add(willSave) }
        archive.isInGallery = { gallery.has($0) }
        return archive
    }

    private func record(_ archive: CameraArchive) throws -> UUID {
        let item = try archive.store.begin(at: Date(), galleryCopy: true)
        try Data([1]).write(to: archive.store.movieURL(item.id))
        try archive.store.finish(item.id)
        return item.id
    }

    private func made(_ gallery: Gallery) throws -> (CameraArchive, UUID) {
        let archive = try empty(gallery)
        return (archive, try record(archive))
    }

    @Test("asked by three at once: one copy, the same answer")
    func once() async throws {
        let gallery = Gallery()
        let (archive, id) = try made(gallery)
        async let first = archive.saveCopy(id)
        async let second: Void = archive.finishCopies()
        async let third = archive.secure(recordingID: "cam1-\(id.uuidString)")
        let answers = await (first, third)
        await second
        #expect(answers == (true, true))
        #expect(gallery.saved.count == 1 && gallery.tries == 1)
        #expect(archive.store.recording(copiedAs: "G1")?.id == id)
    }

    /// `CameraArchive` as the queue's camera: the regia is not in use.
    @Test("nobody will send it: the app's movie goes only once the gallery really has it")
    @MainActor
    func leftOut() async throws {
        let gallery = Gallery()
        let archive = try empty(gallery)
        gallery.isAllowed = false
        let model = Fixture.cameraReady.makeModel(camera: archive)
        await model.setUsesRegia(false)
        let id = try record(archive)
        await model.queueCameraRecordings()
        #expect(model.isLeftOut(recordingID: "cam1-\(id.uuidString)"))
        #expect(await archive.saveCopy(id) == false)
        await model.freeLeftOutRecordings()
        #expect(archive.store.hasMovie(id), "the only one there is")

        // Written down as copied, but the gallery does not show it.
        try archive.store.setGallery(id, .saved(localIdentifier: "GONE"))
        await model.freeLeftOutRecordings()
        #expect(archive.store.hasMovie(id))

        gallery.isAllowed = true
        try archive.store.setGallery(id, .failed)
        await archive.finishCopies()
        await model.freeLeftOutRecordings()
        #expect(gallery.saved.count == 1 && !archive.store.hasMovie(id))
        #expect(archive.store.recording(copiedAs: gallery.saved[0])?.id == id, "picked by hand it is this one")
        await model.setUsesRegia(true)
        #expect(await model.queueCameraRecordings() == 0)
    }

    @Test("a copy that was there already is not made again, and its link is never lost")
    func alreadyThere() async throws {
        let gallery = Gallery()
        let (archive, id) = try made(gallery)
        #expect(await archive.saveCopy(id))
        // As a crash between the gallery and the last note leaves it.
        try archive.store.setGallery(id, .started(localIdentifier: "G1"))
        // The permission is taken away: the copy is there, but not seen.
        gallery.isAllowed = false
        #expect(await archive.saveCopy(id) == false)
        #expect(archive.store.recording(copiedAs: "G1")?.id == id, "not a stranger")
        gallery.isAllowed = true
        #expect(await archive.saveCopy(id))
        #expect(gallery.saved == ["G1"])
        #expect(archive.store.recording(id)?.gallery == .saved(localIdentifier: "G1"))
    }
}

/// The camera's gallery copy, with the simulator's real library (T16.18).
@Suite(
    "Camera recordings and their gallery copy", .serialized,
    .enabled(if: PhotoLibraryAccess.current() == .full, "no library access: run scripts/mac-test.sh"))
struct CameraArchiveTests {
    private func movie(at url: URL) async throws {
        let writer = try MovieWriter(url: url, format: .init(width: 640, height: 360, fps: 30, rotation: 90))
        var made: CVPixelBuffer?
        CVPixelBufferCreate(
            nil, 640, 360, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            [kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()] as CFDictionary, &made)
        let frame = try #require(made)
        for i in 0..<30 {
            try writer.append(frame, at: CMTime(value: CMTimeValue(i), timescale: 30))
            try await Task.sleep(for: .milliseconds(20))
        }
        _ = try await writer.finish()
    }

    @Test("the copy is never a second video: not by itself, not picked by hand")
    func neverTwice() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("arch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = CameraArchive(store: try RecordingStore(root: root))
        let since = Date().addingTimeInterval(-60)
        let item = try archive.store.begin(at: Date(), galleryCopy: true)
        try await movie(at: archive.store.movieURL(item.id))
        try archive.store.finish(item.id)
        #expect(archive.toSend().map(\.recordingID) == [item.recordingID])

        #expect(await archive.saveCopy(item.id))
        let copy = try #require(archive.copyInGallery(item.id))
        let linked = PhotoVideoSource(camera: archive)
        #expect(!linked.recordings(since: since).contains { $0.assetID == copy })
        #expect(linked.transfer(forLocalIdentifier: copy, automatic: false)?.recordingID == item.recordingID)
        // The control: without the link the gallery would send it again.
        #expect(PhotoVideoSource().recordings(since: since).contains { $0.assetID == copy })

        // Delivered: the original goes, the bytes still come from the copy.
        archive.delivered(recordingID: item.recordingID)
        #expect(!archive.store.hasMovie(item.id))
        #expect(archive.toSend().isEmpty)
        let source = try #require(archive.chunkSource(assetID: item.assetID))
        let count = Counter()
        try await source.read { count.add($0.count) }
        #expect(count.value > 0)
    }

    private final class Counter: @unchecked Sendable {
        // @unchecked: `total` is touched only under `lock`.
        private let lock = NSLock()
        private var total = 0
        var value: Int { lock.withLock { total } }
        func add(_ more: Int) { lock.withLock { total += more } }
    }
}
