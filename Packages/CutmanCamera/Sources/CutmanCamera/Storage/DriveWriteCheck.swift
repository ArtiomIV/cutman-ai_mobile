import Foundation

/// Whether a drive takes files at all: makes one, empty, and deletes it.
/// Waits for the drive as long as that takes.
struct DriveWriteCheck: Sendable {
    enum Answer: Sendable, Equatable {
        case writable
        case notWritable(DriveVolume)
        /// It failed, and not because the drive cannot be written: a take may
        /// still try.
        case unknown
    }

    let scratch: DriveScratch
    let failures: DriveFailureLog

    func run(on id: String) -> Answer {
        scratch.cleanUp()
        var stage = DriveFailure.Stage.newFile
        var file: ScopedFile?
        defer { file?.close() }
        do {
            let new = try scratch.drives.newFile(on: id, extension: DriveScratch.fileExtension)
            file = new
            stage = .create
            let note = try scratch.make(new)
            // Not deleted now, it is at the next use: the drive did take it.
            scratch.remove(new, note)
            return .writable
        } catch {
            let volume = file.flatMap { scratch.drives.volume(at: $0.url) }
            let causes = ErrorCause.chain(error)
            failures.add(DriveFailure(work: .writeCheck, stage: stage, causes: causes, volume: volume))
            guard causes.isReadOnlyDrive || volume?.isReadOnly == true else { return .unknown }
            return .notWritable(volume ?? DriveVolume())
        }
    }
}
