import Foundation

/// What a drive really writes, and whether that is enough for ProRes.
public struct DriveSpeed: Sendable, Equatable {
    public var bytesPerSecond: Double

    public init(bytesPerSecond: Double) { self.bytesPerSecond = bytesPerSecond }

    /// Bytes a second. 3840x2160 at 29.97 in the Apple ProRes White Paper
    /// (table of the target data rates); in proportion for the others.
    public static func proRes(_ kind: ProResKind, _ resolution: VideoResolution, fps: Int) -> Double {
        let megabits =
            switch kind {
            case .proxy: 182.0
            case .lt: 410.0
            case .plain: 589.0
            case .hq: 884.0
            }
        return megabits * 1e6 / 8 * Double(resolution.width * resolution.height * fps) / Double(3840 * 2160 * 30)
    }

    /// The speed Apple asks of a drive for ProRes in 4K 60 and in 4K 120
    /// (support.apple.com/109041), of any kind; `nil` = it names none.
    static func apple(_ resolution: VideoResolution, fps: Int) -> Double? {
        guard resolution == .uhd4K, fps > 30 else { return nil }
        return fps > 60 ? 440e6 : 220e6
    }

    /// The reason not to use ProRes here; `nil` = fast enough.
    public func refusal(_ kind: ProResKind, _ resolution: VideoResolution, fps: Int) -> String? {
        let needed = max(Self.proRes(kind, resolution, fps: fps), Self.apple(resolution, fps: fps) ?? 0)
        guard bytesPerSecond < needed else { return nil }
        let (has, wants) = (Int(bytesPerSecond / 1e6), Int((needed / 1e6).rounded(.up)))
        return String(
            localized:
                "Troppo lento per il ProRes \(kind.name) \(resolution.text) \(String(fps)): scrive \(String(has)) MB al secondo, ne servono \(String(wants)). Usa un altro supporto, o un formato più leggero.")
    }
}

/// Writes for a few seconds on a drive and deletes what it wrote. Only for
/// ProRes.
public struct DriveSpeedTest: Sendable {
    static let chunkBytes = 8 * 1024 * 1024

    let drives: any DriveProviding
    let notes: URL
    let failures: DriveFailureLog
    var seconds = 4.0
    /// A fast drive reaches it before the time is over.
    var maxBytes: Int64 = 2 * 1000 * 1000 * 1000

    /// - Parameter folder: on the phone, not on the drive.
    public init(drives: any DriveProviding, folder: URL) {
        self.drives = drives
        notes = folder.appendingPathComponent("drive-speed-test.json")
        failures = DriveFailureLog(folder: folder)
    }

    /// The same notes for the write check: they are never at work together.
    var scratch: DriveScratch {
        DriveScratch(drives: drives, notes: notes, maxBytes: maxBytes + Int64(Self.chunkBytes))
    }
    var writeCheck: DriveWriteCheck { DriveWriteCheck(scratch: scratch, failures: failures) }

    /// Throws `CancellationError` when cancelled; the file is gone either way.
    public func run(on id: String) async throws -> DriveSpeed {
        let stop = Flag()
        return try await withTaskCancellationHandler {
            try await Blocking.run { Result { try write(on: id, stop: stop) } }.get()
        } onCancel: {
            stop.raise()
        }
    }

    private func write(on id: String, stop: Flag) throws -> DriveSpeed {
        scratch.cleanUp()
        guard let drive = drives.drive(id) else { throw DriveError.missing }
        if let free = drive.freeBytes, free < maxBytes + ExternalDrive.reserve { throw DriveError.full }
        var stage = DriveFailure.Stage.newFile
        var file: ScopedFile?
        defer { file?.close() }
        do {
            let new = try drives.newFile(on: id, extension: DriveScratch.fileExtension)
            file = new
            stage = .create
            let note = try scratch.make(new)
            defer { scratch.remove(new, note) }
            stage = .write
            return try fill(new.url, stop: stop)
        } catch {
            if !(error is CancellationError) {
                let volume = file.flatMap { drives.volume(at: $0.url) }
                failures.add(
                    DriveFailure(work: .speedTest, stage: stage, causes: ErrorCause.chain(error), volume: volume))
            }
            throw error
        }
    }

    private func fill(_ url: URL, stop: Flag) throws -> DriveSpeed {
        let handle = try FileHandle(forWritingTo: url)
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
