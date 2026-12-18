import Foundation
import Photos

/// Whether the original of a video can be read now, without internet.
public enum OriginalAvailability: Sendable, Equatable {
    /// The original is on the phone.
    case onDevice
    /// The original is only in iCloud ("Ottimizza spazio"): reading it needs
    /// internet, which evening venues may not have. The app says so instead
    /// of waiting.
    case iCloudOnly
    /// No such asset, or it has no original video resource.
    case unavailable
}

/// Why reading an original failed.
public enum OriginalReadError: Error, Sendable, Equatable {
    /// Only in iCloud (see `OriginalAvailability.iCloudOnly`).
    case notOnDevice
    /// The asset is gone (deleted) or has no original video resource.
    case notFound
    /// PhotoKit failed (domain and code, for the log).
    case failed(domain: String, code: Int)
    /// The surrounding task was cancelled.
    case cancelled

    /// How a PhotoKit error is understood. `PHPhotosErrorNetworkAccessRequired`
    /// (3164) is what a read with `isNetworkAccessAllowed = false` gets for an
    /// original that is only in iCloud.
    public static func classify(_ error: NSError) -> OriginalReadError {
        if error.domain == PHPhotosErrorDomain {
            switch error.code {
            case PHPhotosError.Code.networkAccessRequired.rawValue: return .notOnDevice
            case PHPhotosError.Code.userCancelled.rawValue: return .cancelled
            default: break
            }
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            let inner = classify(underlying)
            if inner == .notOnDevice { return inner }
        }
        return .failed(domain: error.domain, code: error.code)
    }
}

/// The photo library, read only (CLAUDE.md rule 7: the app never writes to
/// it nor deletes from it). Every method needs `LibraryAuthorization.canRead`.
public struct VideoLibrary: Sendable {
    public init() {}

    /// Every video, newest first (no creation date: last).
    public func videos(limit: Int? = nil) -> [LibraryVideo] {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        if let limit { options.fetchLimit = limit }
        return Self.map(PHAsset.fetchAssets(with: options))
    }

    /// The videos created at or after `date`, oldest first (automatic sending).
    public func videos(createdSince date: Date) -> [LibraryVideo] {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(
            format: "mediaType == %d AND creationDate >= %@", PHAssetMediaType.video.rawValue, date as NSDate)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        return Self.map(PHAsset.fetchAssets(with: options))
    }

    /// One video by its `localIdentifier`, or `nil` when it is gone.
    public func video(localIdentifier: String) -> LibraryVideo? {
        let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject
        guard let asset, asset.mediaType == .video else { return nil }
        return Self.describe(asset)
    }

    /// Whether the original is on the phone: starts a read with network
    /// access forbidden and stops at the first chunk. Never downloads.
    public func availability(of localIdentifier: String) async -> OriginalAvailability {
        guard let resource = Self.originalResource(localIdentifier) else { return .unavailable }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false
        let manager = PHAssetResourceManager.default()
        let gate = OnceGate<OriginalAvailability>()
        return await withCheckedContinuation { continuation in
            gate.set(continuation)
            let requestID = manager.requestData(
                for: resource, options: options,
                dataReceivedHandler: { _ in
                    // One byte on the phone is enough: stop here.
                    if gate.resume(.onDevice) { gate.cancelRequest(manager) }
                },
                completionHandler: { error in
                    guard let error else {
                        gate.resume(.onDevice)
                        return
                    }
                    let kind = OriginalReadError.classify(error as NSError)
                    gate.resume(kind == .notOnDevice ? .iCloudOnly : (kind == .cancelled ? .onDevice : .unavailable))
                })
            gate.setRequest(requestID, manager: manager)
        }
    }

    /// Streams the original (`PHAssetResourceType.video`) to `onChunk`, in
    /// order, without ever downloading from iCloud and without a temporary
    /// copy: each chunk is handed over while PhotoKit's handler runs, so a
    /// slow consumer slows the read (no buffering). When `onChunk` throws,
    /// the read stops and that error is rethrown.
    ///
    /// - Returns: the number of bytes read.
    @discardableResult
    public func readOriginal(
        of localIdentifier: String, onChunk: @escaping @Sendable (Data) throws -> Void
    ) async throws -> Int64 {
        guard let resource = Self.originalResource(localIdentifier) else { throw OriginalReadError.notFound }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false
        let manager = PHAssetResourceManager.default()
        let state = ReadState()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int64, any Error>) in
                let requestID = manager.requestData(
                    for: resource, options: options,
                    dataReceivedHandler: { data in
                        guard !state.isStopped else { return }
                        do {
                            try onChunk(data)
                            state.add(Int64(data.count))
                        } catch {
                            if state.stop(with: error) { state.cancelRequest(manager) }
                        }
                    },
                    completionHandler: { error in
                        if let consumerError = state.consumerError {
                            continuation.resume(throwing: consumerError)
                        } else if state.wasCancelled {
                            continuation.resume(throwing: OriginalReadError.cancelled)
                        } else if let error {
                            continuation.resume(throwing: OriginalReadError.classify(error as NSError))
                        } else {
                            continuation.resume(returning: state.bytes)
                        }
                    })
                state.setRequest(requestID, manager: manager)
            }
        } onCancel: {
            state.cancel(manager)
        }
    }

    // MARK: - PhotoKit

    static func originalResource(_ localIdentifier: String) -> PHAssetResource? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject,
            asset.mediaType == .video
        else { return nil }
        let resources = PHAssetResource.assetResources(for: asset)
        return OriginalResource.pick(resources.map(\.type)).map { resources[$0] }
    }

    static func describe(_ asset: PHAsset) -> LibraryVideo {
        let resources = PHAssetResource.assetResources(for: asset)
        let types = resources.map(\.type)
        let original = OriginalResource.pick(types).map { resources[$0] }
        return LibraryVideo(
            localIdentifier: asset.localIdentifier,
            creationDate: asset.creationDate,
            duration: asset.duration,
            originalFilename: original?.originalFilename,
            originalSize: original.flatMap(OriginalResource.fileSize(of:)),
            isEdited: OriginalResource.isEdited(types))
    }

    static func map(_ result: PHFetchResult<PHAsset>) -> [LibraryVideo] {
        var videos: [LibraryVideo] = []
        videos.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in videos.append(describe(asset)) }
        return videos
    }
}

/// Resumes a continuation once, and cancels the PhotoKit request even when
/// the first chunk arrives before `requestData` returned its id.
private final class OnceGate<Value: Sendable>: @unchecked Sendable {
    // @unchecked: every field is touched only under `lock`.
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?
    private var requestID: PHAssetResourceDataRequestID?
    private var cancelWanted = false

    func set(_ continuation: CheckedContinuation<Value, Never>) {
        lock.withLock { self.continuation = continuation }
    }

    /// True the first time only.
    @discardableResult
    func resume(_ value: Value) -> Bool {
        let pending: CheckedContinuation<Value, Never>? = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        pending?.resume(returning: value)
        return pending != nil
    }

    func cancelRequest(_ manager: PHAssetResourceManager) {
        let id: PHAssetResourceDataRequestID? = lock.withLock {
            if requestID == nil { cancelWanted = true }
            return requestID
        }
        if let id { manager.cancelDataRequest(id) }
    }

    func setRequest(_ id: PHAssetResourceDataRequestID, manager: PHAssetResourceManager) {
        let cancelNow: Bool = lock.withLock {
            requestID = id
            return cancelWanted
        }
        if cancelNow { manager.cancelDataRequest(id) }
    }
}

/// The shared state of one streaming read.
private final class ReadState: @unchecked Sendable {
    // @unchecked: every field is touched only under `lock`.
    private let lock = NSLock()
    private var count: Int64 = 0
    private var stopped = false
    private var cancelled = false
    private var error: (any Error)?
    private var requestID: PHAssetResourceDataRequestID?
    private var cancelWanted = false

    var bytes: Int64 { lock.withLock { count } }
    var isStopped: Bool { lock.withLock { stopped } }
    var consumerError: (any Error)? { lock.withLock { error } }
    var wasCancelled: Bool { lock.withLock { cancelled } }

    func add(_ n: Int64) {
        lock.withLock { count += n }
    }

    /// Records the consumer's error; true the first time.
    func stop(with error: any Error) -> Bool {
        lock.withLock {
            guard !stopped else { return false }
            stopped = true
            self.error = error
            return true
        }
    }

    func cancel(_ manager: PHAssetResourceManager) {
        lock.withLock {
            stopped = true
            cancelled = true
        }
        cancelRequest(manager)
    }

    func cancelRequest(_ manager: PHAssetResourceManager) {
        let id: PHAssetResourceDataRequestID? = lock.withLock {
            if requestID == nil { cancelWanted = true }
            return requestID
        }
        if let id { manager.cancelDataRequest(id) }
    }

    func setRequest(_ id: PHAssetResourceDataRequestID, manager: PHAssetResourceManager) {
        let cancelNow: Bool = lock.withLock {
            requestID = id
            return cancelWanted
        }
        if cancelNow { manager.cancelDataRequest(id) }
    }
}
