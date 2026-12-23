import AVFoundation
import CutmanCamera
import CutmanLibrary
import CutmanTransfer
import Foundation
import Testing

@testable import CutmanMobile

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
