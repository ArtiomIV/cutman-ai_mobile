#if DEBUG
    import CutmanCamera
    import Foundation

    /// Drives made of a folder: they come, go, fill up and hang when a fixture
    /// or a test says so.
    final class FixtureDrive: DriveProviding, @unchecked Sendable {
        // @unchecked: every `var` is touched only under `lock`.
        static let ssd = ExternalDrive(id: "T7", name: "Samsung T7", freeBytes: 900_000_000_000, isRecommended: true)
        static let target = SaveTarget.drive(id: ssd.id, name: ssd.name)
        enum Hang { case opening, closing }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("drive-\(UUID().uuidString)")
        let isSupported = true
        private let known: [ExternalDrive]
        private let lock = NSLock()
        private var isHere: Bool
        private var allowed: DriveAccess
        private var broken = false
        private var full = false
        private var readOnly = false
        private var given = 0
        private var gates: [Hang: DispatchSemaphore] = [:]
        private var listeners: [AsyncStream<Void>.Continuation] = []

        init(_ drives: [ExternalDrive] = [ssd], isHere: Bool = true, access: DriveAccess = .granted) throws {
            known = drives
            self.isHere = isHere
            allowed = access
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        var access: DriveAccess { lock.withLock { allowed } }
        /// It is in the list and takes no file.
        var isBroken: Bool { get { lock.withLock { broken } } set { lock.withLock { broken = newValue } } }
        /// As a file system iOS does not write.
        var isReadOnly: Bool {
            get { lock.withLock { readOnly } }
            set { lock.withLock { readOnly = newValue } }
        }
        func volume(at file: URL) -> DriveVolume? {
            DriveVolume(format: isReadOnly ? "Windows NT File System (NTFS)" : "ExFAT", isReadOnly: isReadOnly)
        }
        /// From now on it takes nothing more.
        var isFull: Bool { get { lock.withLock { full } } set { lock.withLock { full = newValue } } }
        /// Without those of the speed test.
        var movies: Int {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).count { $0.hasSuffix(".MOV") }
        }

        func plug(_ isHere: Bool) {
            lock.withLock { self.isHere = isHere }
            lock.withLock { listeners }.forEach { $0.yield() }
        }

        func hang(at what: Hang) { lock.withLock { gates[what] = DispatchSemaphore(value: 0) } }
        func release(_ what: Hang) { lock.withLock { gates.removeValue(forKey: what) }?.signal() }
        private func wait(_ here: Hang) {
            guard let gate = lock.withLock({ gates[here] }) else { return }
            gate.wait()
            // For the others that wait there.
            gate.signal()
        }

        func requestAccess() async -> Bool {
            lock.withLock {
                if allowed == .notAsked { allowed = .granted }
                return allowed == .granted
            }
        }
        var drives: [ExternalDrive] {
            guard lock.withLock({ isHere }) else { return [] }
            guard isFull else { return known }
            return known.map { drive in
                var drive = drive
                drive.freeBytes = 0
                return drive
            }
        }
        func changes() -> AsyncStream<Void> { AsyncStream { stream in lock.withLock { listeners.append(stream) } } }
        func newFile(on id: String, extension: String) throws -> ScopedFile {
            wait(.opening)
            guard drive(id) != nil else { throw DriveError.missing }
            guard !isBroken else { throw DriveError.noFile }
            guard !isReadOnly else { return ScopedFile(own: folder.appendingPathComponent("DCIM/IMG_0001.\(`extension`)")) }
            let number = lock.withLock {
                given += 1
                return given
            }
            return ScopedFile(
                folder.appendingPathComponent(String(format: "IMG_%04d.\(`extension`)", number)), start: { _ in true },
                stop: { _ in self.wait(.closing) })
        }
    }
#endif
