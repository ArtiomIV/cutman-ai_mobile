import CryptoKit
import CutmanLibrary
import CutmanProtocol
import CutmanTransfer
import Foundation
import Photos
import Testing

@testable import CutmanMobile

/// The videos `scripts/mac-test.sh` put in the simulator's library
/// (`xcrun simctl addmedia`), passed as
/// `TEST_RUNNER_CUTMAN_PHOTO_FIXTURES="name:size:sha256;…"` (xcodebuild hands
/// `TEST_RUNNER_` variables to the tests without the prefix).
enum PhotoFixtures {
    struct Fixture: Sendable, CustomTestStringConvertible {
        let name: String
        let size: Int64
        let sha256: String
        var testDescription: String { name }
    }

    static let all: [Fixture] = parse(ProcessInfo.processInfo.environment["CUTMAN_PHOTO_FIXTURES"])

    static func parse(_ text: String?) -> [Fixture] {
        (text ?? "").split(separator: ";").compactMap { entry in
            let fields = entry.split(separator: ":").map(String.init)
            guard fields.count == 3, let size = Int64(fields[1]), fields[2].count == 64 else { return nil }
            return Fixture(name: fields[0], size: size, sha256: fields[2])
        }
    }
}

private func hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

/// PhotoKit for real, on the simulator: listing, original size, streaming
/// into parts. Runs only when the script passed the fixtures; the script then
/// checks that this suite passed (a skip there is a failure).
@Suite(
    "PhotoKit library on the simulator", .serialized,
    .enabled(if: !PhotoFixtures.all.isEmpty, "no CUTMAN_PHOTO_FIXTURES: run scripts/mac-test.sh"))
struct PhotoLibraryTests {
    private let library = VideoLibrary()

    private func video(named name: String) throws -> LibraryVideo {
        let matches = library.videos().filter { $0.originalFilename == name }
        return try #require(matches.first, "\(name) is not in the simulator's library")
    }

    @Test("full access, granted by the script")
    func access() {
        #expect(PhotoLibraryAccess.current() == .full)
    }

    @Test("listing: newest first, every fixture with its original name, size and duration")
    func listing() throws {
        let videos = library.videos()
        let dates = videos.compactMap(\.creationDate)
        #expect(dates == dates.sorted(by: >), "newest first")
        for fixture in PhotoFixtures.all {
            let video = try video(named: fixture.name)
            #expect(video.originalSize == fixture.size, "\(fixture.name): size of the original")
            #expect(video.duration > 0)
            #expect(!video.isEdited)
            #expect(video.recordingID == RecordingID.make(localIdentifier: video.localIdentifier))
            #expect(library.video(localIdentifier: video.localIdentifier) == video)
        }
        #expect(library.video(localIdentifier: "no-such-asset/L0/001") == nil)
    }

    /// T16.13: the look at the whole library done at every wake.
    @Test("the catch-up's look: a video from its own creation moment on, never after it; undated never; all automatic")
    func recordingsSince() throws {
        let source = PhotoVideoSource(library: library)
        let all = source.recordings(since: .distantPast)
        #expect(all.allSatisfy { $0.automatic })
        for fixture in PhotoFixtures.all {
            let video = try video(named: fixture.name)
            guard let created = video.creationDate else {
                #expect(!all.contains { $0.assetID == video.localIdentifier }, "\(fixture.name): no date, never automatic")
                continue
            }
            #expect(source.recordings(since: created).contains { $0.recordingID == video.recordingID }, "\(fixture.name)")
            #expect(
                !source.recordings(since: created.addingTimeInterval(1)).contains { $0.recordingID == video.recordingID },
                "\(fixture.name): recorded before the switch-on")
        }
        #expect(source.recordings(since: Date().addingTimeInterval(60)).isEmpty)
    }

    @Test("the originals are on the phone (no iCloud download needed)")
    func availability() async throws {
        for fixture in PhotoFixtures.all {
            let video = try video(named: fixture.name)
            #expect(await library.availability(of: video.localIdentifier) == .onDevice)
        }
        #expect(await library.availability(of: "no-such-asset/L0/001") == .unavailable)
    }

    @Test("streaming the original into parts: same bytes as the file given to the simulator",
          arguments: PhotoFixtures.all)
    func streamIntoParts(_ fixture: PhotoFixtures.Fixture) async throws {
        let video = try video(named: fixture.name)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        // Small parts, so even these short videos span many of them.
        let writer = try PartWriter(directory: directory, partSize: 64 * 1024)
        let read = try await library.readOriginal(of: video.localIdentifier) { try writer.append($0) }
        let file = try writer.finish()
        #expect(read == fixture.size)
        #expect(file.size == fixture.size)
        #expect(file.sha256 == fixture.sha256)
        #expect(file.parts.count == Int((fixture.size + 65_535) / 65_536))
        var whole = Data()
        for part in file.parts {
            let bytes = try Data(contentsOf: directory.appendingPathComponent(StagingArea.partFileName(part.index)))
            #expect(hex(bytes) == part.sha256)
            whole.append(bytes)
        }
        #expect(hex(whole) == fixture.sha256)
    }

    @Test("the queue prepares a library video through the app's glue")
    func queuePreparesFromTheLibrary() async throws {
        let fixture = try #require(PhotoFixtures.all.last)
        let video = try video(named: fixture.name)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = TransferStore(modelContainer: try TransferStore.makeContainer(url: nil))
        let coordinator = TransferCoordinator(
            store: store, server: UnreachableServer(), transport: NoTransport(),
            staging: StagingArea(root: folder), tokens: UploadTokenVault(store: InMemorySecretStore()))
        let item = try await coordinator.enqueue(NewTransfer(video, automatic: false))
        #expect(item.recordingID == video.recordingID)
        #expect(item.originalName == fixture.name)
        let ready = try await coordinator.prepare(item.id, from: PhotoChunkSource(localIdentifier: video.localIdentifier))
        #expect(ready.state == .queued)
        #expect(ready.size == fixture.size)
        #expect(ready.sha256 == fixture.sha256)
    }

    @Test("a reader stopped by its consumer rethrows the consumer's error")
    func consumerStops() async throws {
        struct Full: Error, Equatable {}
        let video = try video(named: try #require(PhotoFixtures.all.first).name)
        await #expect(throws: Full()) {
            try await library.readOriginal(of: video.localIdentifier) { _ in throw Full() }
        }
        await #expect(throws: OriginalReadError.notFound) {
            try await library.readOriginal(of: "no-such-asset/L0/001") { _ in }
        }
    }

    @Test("automatic sending: videos already in the library never come out, a new recording does")
    func autoSendSeesOnlyNewVideos() async throws {
        // Test-only: the app itself never writes to the library. One marker
        // asset, made on the first run and reused after: «a recording after
        // the switch» is the marker's creation date moved to now, so the
        // library does not grow run after run (deleting would need a tap on
        // the system's confirmation, which a test cannot give).
        let marker = try await markerVideo()
        let past = Date(timeIntervalSinceNow: -24 * 3600)
        if (marker.creationDate ?? .distantFuture) > past {
            try await setCreationDate(past, of: marker.localIdentifier)
        }

        // Whole seconds: the library may store creation dates without the fraction.
        let switchedOn = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let watcher = NewVideoWatcher(cutoff: AutoSendCutoff(enabledAt: switchedOn))
        let stream = watcher.videos()
        defer { watcher.stop() }
        try await setCreationDate(Date(), of: marker.localIdentifier)
        let first = await firstElement(of: stream, timeout: .seconds(20))
        #expect(first?.localIdentifier == marker.localIdentifier, "the first video out is the new one, none of the old ones")
        #expect(library.videos().filter { $0.originalFilename == Self.markerName }.count == 1)
    }

    private static let markerName = "cmwatch-marker.mov"

    /// The marker asset, created (dated in the past) when missing.
    private func markerVideo() async throws -> LibraryVideo {
        if let found = library.videos().first(where: { $0.originalFilename == Self.markerName }) {
            return found
        }
        let source = try video(named: try #require(PhotoFixtures.all.first).name)
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: copy) }
        let collected = DataBox()
        try await library.readOriginal(of: source.localIdentifier) { collected.append($0) }
        try collected.data.write(to: copy)
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = Self.markerName
            request.addResource(with: .video, fileURL: copy, options: options)
            request.creationDate = Date(timeIntervalSinceNow: -24 * 3600)
        }
        return try video(named: Self.markerName)
    }

    private func setCreationDate(_ date: Date, of localIdentifier: String) async throws {
        try #require(PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).count == 1)
        try await PHPhotoLibrary.shared().performChanges {
            // Fetched here: a PHAsset does not cross into the change block.
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject
            else { return }
            PHAssetChangeRequest(for: asset).creationDate = date
        }
    }
}

/// A server that never answers (the preparation never talks to the regia).
private struct UnreachableServer: UploadServer {
    func me() async throws(MobileAPIError) -> MeOut { throw .transport(.notConnectedToInternet) }
    func openUpload(_ request: UploadCreate) async throws(MobileAPIError) -> UploadOpenResult {
        throw .transport(.notConnectedToInternet)
    }
    func uploadStatus(uploadID: String, timeout: Duration?) async throws(MobileAPIError) -> UploadStatusOut {
        throw .transport(.notConnectedToInternet)
    }
    func cancelUpload(uploadID: String) async throws(MobileAPIError) -> UploadCancelled {
        throw .transport(.notConnectedToInternet)
    }
}

private struct NoTransport: PartTransport {
    func attach(_ sink: any PartEventSink) async {}
    func start(_ parts: [PartUpload], token: Secret) async {}
    func inFlight(uploadID: String) async -> Set<Int> { [] }
    func cancel(uploadID: String) async {}
    func invalidate() async {}
}

private final class DataBox: @unchecked Sendable {
    // @unchecked: `data` is touched only under `lock`.
    private let lock = NSLock()
    private var bytes = Data()
    var data: Data { lock.withLock { bytes } }
    func append(_ chunk: Data) { lock.withLock { bytes.append(chunk) } }
}

private func firstElement<T: Sendable>(of stream: AsyncStream<T>, timeout: Duration) async -> T? {
    await withTaskGroup(of: T?.self) { group in
        group.addTask {
            var iterator = stream.makeAsyncIterator()
            return await iterator.next()
        }
        group.addTask {
            try? await Task.sleep(for: timeout)
            return nil
        }
        let result = await group.next() ?? nil
        group.cancelAll()
        return result
    }
}
