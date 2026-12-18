import Foundation
import Photos

/// The pure part of the automatic sending: which videos to yield. A video is
/// yielded once, and only when `AutoSendCutoff` allows it (created at or
/// after the switch-on moment). Videos already in the library never pass.
public struct AutoSendFilter: Sendable {
    public let cutoff: AutoSendCutoff
    private var seen: Set<String> = []

    public init(cutoff: AutoSendCutoff) {
        self.cutoff = cutoff
    }

    /// The videos of `candidates` to send now, in the order given; remembers
    /// them so a later call never yields them again.
    public mutating func admit(_ candidates: [LibraryVideo]) -> [LibraryVideo] {
        var admitted: [LibraryVideo] = []
        for video in candidates where cutoff.allowsAutomaticSend(creationDate: video.creationDate) {
            if seen.insert(video.localIdentifier).inserted {
                admitted.append(video)
            }
        }
        return admitted
    }
}

/// Watches the library while the app is open and yields every NEW video
/// created at or after the switch-on moment (ARCHITETTURA § 5.3).
///
/// On start, and at every change of the library, it fetches the videos
/// created since the cutoff (a small fetch: the predicate is on the date) and
/// yields those it has not yielded yet. A rescan instead of PhotoKit's change
/// details also catches videos recorded while the app was suspended (iOS
/// sends one change when the app comes back). The queue is idempotent per
/// recording, so a video yielded again after a relaunch is not sent twice.
///
/// Needs full library access: with limited access iOS does not add new
/// Camera recordings to the selection (`LibraryAuthorization.canSeeNewRecordings`).
public final class NewVideoWatcher: NSObject, PHPhotoLibraryChangeObserver, @unchecked Sendable {
    // @unchecked: `filter` and `continuation` are touched only under `lock`;
    // PhotoKit calls `photoLibraryDidChange` on a background queue.
    private let lock = NSLock()
    private var filter: AutoSendFilter
    private var continuation: AsyncStream<LibraryVideo>.Continuation?
    private let library: VideoLibrary
    private let cutoff: AutoSendCutoff

    public init(cutoff: AutoSendCutoff, library: VideoLibrary = VideoLibrary()) {
        self.filter = AutoSendFilter(cutoff: cutoff)
        self.cutoff = cutoff
        self.library = library
    }

    /// The new videos, as they appear. Only one stream per watcher; it ends
    /// when the consumer stops iterating (or `stop()` is called).
    public func videos() -> AsyncStream<LibraryVideo> {
        let (stream, continuation) = AsyncStream.makeStream(of: LibraryVideo.self)
        lock.withLock { self.continuation = continuation }
        continuation.onTermination = { [weak self] _ in self?.stop() }
        PHPhotoLibrary.shared().register(self)
        scan()
        return stream
    }

    /// Stops watching (the switch was turned off).
    public func stop() {
        PHPhotoLibrary.shared().unregisterChangeObserver(self)
        let pending: AsyncStream<LibraryVideo>.Continuation? = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        pending?.finish()
    }

    public func photoLibraryDidChange(_ changeInstance: PHChange) {
        scan()
    }

    private func scan() {
        let watching = lock.withLock { self.continuation != nil }
        let candidates = watching ? library.videos(createdSince: cutoff.enabledAt) : []
        let (admitted, sink) = lock.withLock { (filter.admit(candidates), self.continuation) }
        for video in admitted {
            sink?.yield(video)
        }
    }
}
