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
    /// Adds the file to the gallery (`GalleryWriter.save`).
    var addToGallery: @Sendable (URL, String, Date, @escaping @Sendable (String) -> Void) async throws -> String = {
        try await GalleryWriter().save($0, name: $1, created: $2, willSave: $3)
    }
    /// Whether the gallery has it, as far as the app may look.
    var isInGallery: @Sendable (String) -> Bool = { VideoLibrary().video(localIdentifier: $0) != nil }
    private let copies = CopiesRunning()

    init(store: RecordingStore) {
        self.store = store
    }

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
        store.forRegia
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

    /// The safety copy, made once: whoever asks while it is being made waits
    /// for that one.
    @discardableResult
    func saveCopy(_ id: UUID) async -> Bool {
        await copies.once(id) { await makeCopy(id) }
    }

    /// The link is on disk before the library knows the video, so it is never
    /// sent a second time.
    private func makeCopy(_ id: UUID) async -> Bool {
        guard let item = store.recording(id) else { return false }
        var earlier: String?
        switch item.gallery {
        case .started(let identifier), .saved(let identifier):
            if isInGallery(identifier) {
                try? store.setGallery(id, .saved(localIdentifier: identifier))
                store.freeIfSafe(id)
                return true
            }
            earlier = identifier
        case .off, .wanted, .failed: break
        }
        guard store.hasMovie(id) else { return false }
        let store = store
        do {
            let identifier = try await addToGallery(store.movieURL(id), item.originalName, item.startedAt) {
                try? store.setGallery(id, .started(localIdentifier: $0))
            }
            try store.setGallery(id, .saved(localIdentifier: identifier))
            store.freeIfSafe(id)
            return true
        } catch {
            // Without the Photos permission every video looks missing: the
            // link to an earlier copy is kept, or it would be a stranger.
            try? store.setGallery(id, earlier.map { .started(localIdentifier: $0) } ?? .failed)
            return false
        }
    }

    /// At launch: copies interrupted half-way are checked, those missing are
    /// made.
    func finishCopies() async {
        for item in store.everything where item.state == .finished {
            switch item.gallery {
            case .started, .wanted, .failed: await saveCopy(item.id)
            case .off, .saved: break
            }
        }
    }

    func copyInGallery(_ id: UUID) -> String? {
        guard case .saved(let identifier) = store.recording(id)?.gallery,
            isInGallery(identifier)
        else { return nil }
        return identifier
    }

    private func size(_ id: UUID) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: store.movieURL(id).path))?[.size] as? Int64
    }
}

/// The gallery copies being made now, one for each recording.
private actor CopiesRunning {
    private var running: [UUID: Task<Bool, Never>] = [:]

    func once(_ id: UUID, _ work: @escaping @Sendable () async -> Bool) async -> Bool {
        if let same = running[id] { return await same.value }
        let task = Task { await work() }
        running[id] = task
        let done = await task.value
        running[id] = nil
        return done
    }
}
