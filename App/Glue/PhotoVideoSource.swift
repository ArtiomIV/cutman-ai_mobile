import CutmanAppModel
import CutmanLibrary
import CutmanTransfer
import Foundation

/// The library as `AppModel` sees it, over PhotoKit (CutmanLibrary). Read
/// only: the app never writes to nor deletes from the gallery (rule 7).
struct PhotoVideoSource: VideoSource {
    let library: VideoLibrary

    init(library: VideoLibrary = VideoLibrary()) {
        self.library = library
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
        library.video(localIdentifier: id).map { NewTransfer($0, automatic: automatic) }
    }

    func chunkSource(for item: TransferItem) -> (any ChunkSource)? {
        guard library.video(localIdentifier: item.assetID) != nil else { return nil }
        return PhotoChunkSource(localIdentifier: item.assetID, library: library)
    }

    func recordings(since: Date) -> [NewTransfer] {
        let cutoff = AutoSendCutoff(enabledAt: since)
        return library.videos(createdSince: since)
            .filter { cutoff.allowsAutomaticSend(creationDate: $0.creationDate) }
            .map { NewTransfer($0, automatic: true) }
    }

    func newRecordings(since: Date) -> AsyncStream<NewTransfer> {
        let watcher = NewVideoWatcher(cutoff: AutoSendCutoff(enabledAt: since), library: library)
        let videos = watcher.videos()
        return AsyncStream { continuation in
            let task = Task {
                for await video in videos {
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
