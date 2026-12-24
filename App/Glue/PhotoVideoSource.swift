import CutmanAppModel
import CutmanCamera
import CutmanLibrary
import CutmanTransfer
import Foundation

/// The library as `AppModel` sees it, over PhotoKit (CutmanLibrary). Read
/// only. A video that is the copy of a camera recording is that recording:
/// never sent by itself, and picked by hand it is `cam1-…`, not a new video.
struct PhotoVideoSource: VideoSource {
    let library: VideoLibrary
    let camera: CameraArchive?

    init(library: VideoLibrary = VideoLibrary(), camera: CameraArchive? = nil) {
        self.library = library
        self.camera = camera
    }

    private func isCameraCopy(_ localIdentifier: String) -> Bool {
        camera?.store.recording(copiedAs: localIdentifier) != nil
    }

    func access() -> LibraryAccess {
        Self.access(PhotoLibraryAccess.current())
    }

    func requestAccess() async -> LibraryAccess {
        Self.access(await PhotoLibraryAccess.request())
    }

    static func access(_ authorization: LibraryAuthorization) -> LibraryAccess {
        switch authorization {
        case .notDetermined: .notDetermined
        case .restricted, .denied: .denied
        case .limited: .limited
        case .full: .full
        }
    }

    func transfer(forLocalIdentifier id: String, automatic: Bool) -> NewTransfer? {
        if let camera, let recording = camera.store.recording(copiedAs: id) {
            // For a Log its Standard, if it has one: only that goes to the regia.
            return recording.kind.isForRegia ? camera.transfer(recording) : nil
        }
        return library.video(localIdentifier: id).map { NewTransfer($0, automatic: automatic) }
    }

    func isOriginal(localIdentifier id: String) -> Bool {
        guard let camera, camera.store.original(copiedAs: id) != nil, let sent = camera.store.recording(copiedAs: id)
        else { return false }
        // A Standard that cannot be picked is picked through its Log.
        return !sent.kind.isForRegia || camera.copyInGallery(sent.id) != nil
    }

    func chunkSource(for item: TransferItem) -> (any ChunkSource)? {
        if StoredRecording.id(assetID: item.assetID) != nil { return camera?.chunkSource(assetID: item.assetID) }
        guard library.video(localIdentifier: item.assetID) != nil else { return nil }
        return PhotoChunkSource(localIdentifier: item.assetID, library: library)
    }

    func recordings(since: Date) -> [NewTransfer] {
        let cutoff = AutoSendCutoff(enabledAt: since)
        return library.videos(createdSince: since)
            .filter { cutoff.allowsAutomaticSend(creationDate: $0.creationDate) && !isCameraCopy($0.localIdentifier) }
            .map { NewTransfer($0, automatic: true) }
    }

    func newRecordings(since: Date) -> AsyncStream<NewTransfer> {
        let watcher = NewVideoWatcher(cutoff: AutoSendCutoff(enabledAt: since), library: library)
        let videos = watcher.videos()
        return AsyncStream { continuation in
            let task = Task {
                for await video in videos where !isCameraCopy(video.localIdentifier) {
                    continuation.yield(NewTransfer(video, automatic: true))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
                watcher.stop()
            }
        }
    }
}
