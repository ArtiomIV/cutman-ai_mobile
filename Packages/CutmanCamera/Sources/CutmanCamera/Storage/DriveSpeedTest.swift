import Foundation

/// What a drive really writes, and whether that is enough for ProRes.
public struct DriveSpeed: Sendable, Equatable {
    public var bytesPerSecond: Double

    public init(bytesPerSecond: Double) { self.bytesPerSecond = bytesPerSecond }

    /// ProRes 422 HQ, 3840x2160 at 29.97: 884 Mb/s (Apple ProRes White Paper,
    /// table of the target data rates); in proportion for the others.
    public static func proRes(_ resolution: VideoResolution, fps: Int) -> Double {
        884e6 / 8 * Double(resolution.width * resolution.height * fps) / Double(3840 * 2160 * 30)
    }

    /// The reason not to use ProRes here; `nil` = fast enough.
    public func refusal(_ resolution: VideoResolution, fps: Int) -> String? {
        let needed = Self.proRes(resolution, fps: fps)
        guard bytesPerSecond < needed else { return nil }
        let (has, wants) = (Int(bytesPerSecond / 1e6), Int((needed / 1e6).rounded(.up)))
        return "Troppo lenta per il ProRes \(resolution.text) \(fps): scrive \(has) MB al secondo, ne servono \(wants). "
            + "Usa il Log."
    }
}

/// Writes for a few seconds on a drive and deletes what it wrote. Only for
/// ProRes. A test killed half-way is deleted at the next use: `notes`, on the
/// phone, says which file it was.
public struct DriveSpeedTest: Sendable {
    /// Marks our files: iOS chooses the name, we only the extension.
    static let fileExtension = "CTM"
    static let chunkBytes = 8 * 1024 * 1024

    let drives: any DriveProviding
    let notes: URL
    var seconds = 4.0
    /// A fast drive reaches it before the time is over.
    var maxBytes: Int64 = 2 * 1000 * 1000 * 1000

    /// - Parameter folder: on the phone, not on the drive.
    public init(drives: any DriveProviding, folder: URL) {
        self.drives = drives
        notes = folder.appendingPathComponent("drive-speed-test.json")
    }

    private struct Note: Codable, Equatable {
        var name: String
        var bookmark: Data
    }

    /// Throws `CancellationError` when cancelled; the file is gone either way.
    public func run(on id: String) async throws -> DriveSpeed {
        cleanUp()
        guard let drive = drives.drive(id) else { throw DriveError.missing }
        if let free = drive.freeBytes, free < maxBytes + ExternalDrive.reserve { throw DriveError.full }
        let stop = Flag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Seconds of blocking writes: not on Swift's own threads.
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try write(on: id, stop: stop) })
                }
            }
        } onCancel: {
            stop.raise()
        }
    }

    private func write(on id: String, stop: Flag) throws -> DriveSpeed {
        let file = try drives.newFile(on: id, extension: Self.fileExtension)
        // Never over a file that is already there.
        try Data().write(to: file.url, options: .withoutOverwriting)
        let note = file.bookmark().map { Note(name: file.url.lastPathComponent, bookmark: $0) }
        if let note { save(saved + [note]) }
        defer {
            // Pulled out meanwhile: the note stays, for when it comes back.
            if (try? FileManager.default.removeItem(at: file.url)) != nil { save(saved.filter { $0 != note }) }
            file.close()
        }
        let handle = try FileHandle(forWritingTo: file.url)
        defer { try? handle.close() }
        // Without it the phone's memory is measured, not the drive.
        _ = fcntl(handle.fileDescriptor, F_NOCACHE, 1)
        // Noise: some drives compress.
        let noise = (0..<Self.chunkBytes / 8).map { _ in UInt64.random(in: .min ... .max) }
        let chunk = noise.withUnsafeBytes { Data($0) }
        let started = DispatchTime.now().uptimeNanoseconds
        func elapsed() -> Double { Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9 }
        var written: Int64 = 0
        while elapsed() < seconds, written < maxBytes {
            if stop.isRaised { throw CancellationError() }
            try handle.write(contentsOf: chunk)
            written += Int64(chunk.count)
        }
        DiskFlush.flush(handle.fileDescriptor)
        return DriveSpeed(bytesPerSecond: Double(written) / elapsed())
    }

    /// What killed tests left on the drives that are here.
    func cleanUp() {
        save(saved.filter { !isGone($0) })
    }

    private func isGone(_ note: Note) -> Bool {
        guard let file = ScopedFile.resolve(note.bookmark) else { return false }
        // Nothing but our own test, whatever the bookmark leads to now.
        guard file.url.lastPathComponent == note.name, file.url.pathExtension == Self.fileExtension else { return true }
        return (try? FileManager.default.removeItem(at: file.url)) != nil
    }

    private var saved: [Note] {
        (try? JSONDecoder().decode([Note].self, from: Data(contentsOf: notes))) ?? []
    }

    private func save(_ list: [Note]) {
        if list.isEmpty {
            try? FileManager.default.removeItem(at: notes)
        } else {
            try? JSONEncoder().encode(list).write(to: notes, options: .atomic)
        }
    }
}

enum DiskFlush {
    /// Down to the drive itself, not only out of the phone's memory.
    static func flush(_ descriptor: Int32) {
        if fcntl(descriptor, F_FULLFSYNC) == -1 { fsync(descriptor) }
    }
}

/// Raised once, from any thread.
final class Flag: @unchecked Sendable {
    // @unchecked: touched only under `lock`.
    private let lock = NSLock()
    private var isUp = false
    var isRaised: Bool { lock.withLock { isUp } }
    func raise() { lock.withLock { isUp = true } }
}
