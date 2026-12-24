import Foundation

/// A file whose access iOS opens and wants closed again, once each. Closed by
/// `close`, or at the latest when nobody holds it any more.
public final class ScopedFile: @unchecked Sendable {
    // @unchecked: `end` is touched only under `lock`.
    public let url: URL
    private let lock = NSLock()
    private var end: (@Sendable () -> Void)?

    /// - Parameters:
    ///   - start: opens the access; false = there was nothing to open, and
    ///     nothing must be closed.
    public init(
        _ url: URL, start: (URL) -> Bool = { $0.startAccessingSecurityScopedResource() },
        stop: @escaping @Sendable (URL) -> Void = { $0.stopAccessingSecurityScopedResource() }
    ) {
        self.url = url
        if start(url) { end = { stop(url) } }
    }

    /// A file of the app's own folder: nothing to open.
    public convenience init(own url: URL) { self.init(url, start: { _ in false }) }

    public func close() {
        let last = lock.withLock {
            defer { end = nil }
            return end
        }
        last?()
    }

    deinit { end?() }

    /// To find the file again after the app was closed. The file must exist
    /// and its access be open.
    func bookmark() -> Data? { try? url.bookmarkData() }

    /// `nil` = not reachable now (the drive is not there) or not there at all.
    static func resolve(_ bookmark: Data) -> ScopedFile? {
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &isStale) else { return nil }
        let file = ScopedFile(url)
        return FileManager.default.fileExists(atPath: url.path) ? file : nil
    }
}
