import CutmanAppModel
import CutmanCamera
import CutmanLibrary
import CutmanTransfer
import Foundation

/// The camera's recordings for the queue and the gallery (T16.18): joins
/// three packages that do not know each other (CLAUDE.md rule 3).
struct CameraArchive: CameraRecordings {
    let store: RecordingStore
    var library = VideoLibrary()
    var gallery = GalleryWriter()

    /// `Application Support/Camera`; `nil` when it cannot be made (disk full).
    static let live: CameraArchive? = {
        guard
            let support = try? FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true),
            let store = try? RecordingStore(root: support.appendingPathComponent("Camera", isDirectory: true))
        else { return nil }
        return CameraArchive(store: store)
    }()

    // MARK: - Queue

    func toSend() -> [NewTransfer] {
        store.all
            .filter { $0.state == .finished && !$0.delivered && store.hasMovie($0.id) }
            .map(transfer)
    }

    func transfer(_ recording: StoredRecording) -> NewTransfer {
        NewTransfer(
            recordingID: recording.recordingID, assetID: recording.assetID, originalName: recording.originalName,
            creationDate: recording.startedAt, expectedSize: size(recording.id), automatic: true)
    }

    /// The bytes: the original, or its gallery copy once the original is gone.
    func chunkSource(assetID: String) -> (any ChunkSource)? {
        guard let id = StoredRecording.id(assetID: assetID) else { return nil }
        if store.hasMovie(id) { return FileChunkSource(url: store.movieURL(id)) }
        guard let copy = copyInGallery(id) else { return nil }
        return PhotoChunkSource(localIdentifier: copy, library: library)
    }

    func secure(recordingID: String) async -> Bool {
        guard let id = StoredRecording.id(recordingID: recordingID), store.hasMovie(id) else { return true }
        if copyInGallery(id) != nil { return true }
        return await saveCopy(id)
    }

    func delivered(recordingID: String) {
        guard let id = StoredRecording.id(recordingID: recordingID), let item = store.recording(id) else { return }
        if item.delivered {
            store.freeIfSafe(id)
        } else {
            try? store.markDelivered(id)
        }
    }

    func removed(recordingID: String, deletingVideo: Bool) {
        guard let id = StoredRecording.id(recordingID: recordingID) else { return }
        if deletingVideo {
            store.deleteMovie(id)
        } else if copyInGallery(id) != nil {
            // Really there, not only written down: the user may have deleted it.
            store.freeIfInGallery(id)
        }
    }

    // MARK: - Gallery

    /// The safety copy. The link is on disk before the library knows the
    /// video, so it is never sent a second time.
    @discardableResult
    func saveCopy(_ id: UUID) async -> Bool {
        guard let item = store.recording(id), store.hasMovie(id) else { return false }
        let store = store
        do {
            let identifier = try await gallery.save(
                store.movieURL(id), name: item.originalName, created: item.startedAt
            ) { try? store.setGallery(id, .started(localIdentifier: $0)) }
            try store.setGallery(id, .saved(localIdentifier: identifier))
            store.freeIfSafe(id)
            return true
        } catch {
            try? store.setGallery(id, .failed)
            return false
        }
    }

    /// At launch: copies interrupted half-way are checked, those missing are
    /// made.
    func finishCopies() async {
        for item in store.all where item.state == .finished {
            switch item.gallery {
            case .started(let identifier):
                if library.video(localIdentifier: identifier) != nil {
                    try? store.setGallery(item.id, .saved(localIdentifier: identifier))
                    store.freeIfSafe(item.id)
                } else {
                    await saveCopy(item.id)
                }
            case .wanted, .failed:
                await saveCopy(item.id)
            case .off, .saved:
                break
            }
        }
    }

    func copyInGallery(_ id: UUID) -> String? {
        guard case .saved(let identifier) = store.recording(id)?.gallery,
            library.video(localIdentifier: identifier) != nil
        else { return nil }
        return identifier
    }

    private func size(_ id: UUID) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: store.movieURL(id).path))?[.size] as? Int64
    }
}
