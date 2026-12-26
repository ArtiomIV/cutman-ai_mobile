import AVFoundation
import Foundation

/// A take about to start: its plan, and where each file goes. It writes down
/// every file before the first frame, so that a crash leaves a trace.
public struct Take: Sendable {
    public let plan: TakePlan
    let store: RecordingStore
    let drives: any DriveProviding
    let standard: StandardWork?
    let now: @Sendable () -> Date
    /// The second file stopped by itself. From any thread.
    let secondStopped: @Sendable (SecondFile.Stop) -> Void
    /// For a second no frame could be converted for the regia, or cut for any
    /// file (`hasOther` = false). From the frames' queue.
    let standardMissing: @Sendable (_ hasOther: Bool) -> Void
    let id: UUID
    let shape: VideoShape
    /// Of its files, clockwise degrees.
    let rotation: Int
    private let begun = Begun()

    init(
        plan: TakePlan, store: RecordingStore, drives: any DriveProviding, settings: CameraSettings, rates: FormatRates,
        rotation: Int = 0, now: @escaping @Sendable () -> Date, id: UUID = UUID(),
        secondStopped: @escaping @Sendable (SecondFile.Stop) -> Void,
        standardMissing: @escaping @Sendable (_ hasOther: Bool) -> Void = { _ in }
    ) {
        self.id = id
        self.rotation = rotation
        shape = settings.shape
        self.standardMissing = standardMissing
        self.plan = plan
        self.store = store
        self.drives = drives
        self.now = now
        self.secondStopped = secondStopped
        standard =
            plan.makesStandardAfter ? StandardWork(settings: settings, bytesPerMinute: rates[.standard]) : nil
    }

    func newMain(_ main: TakePlan.Main) throws -> URL {
        try beginOnPhone(galleryCopy: main.galleryCopy, RecordingKind(take: id), isMain: true)
    }

    private func beginOnPhone(galleryCopy: Bool, _ kind: RecordingKind, isMain: Bool) throws -> URL {
        let new = try store.begin(at: now(), galleryCopy: galleryCopy, kind: kind).id
        let url = store.movieURL(new)
        begun.add(.init(id: new, isMain: isMain, isOnDrive: false), at: url)
        return url
    }

    func newSecond(_ second: TakePlan.Second) throws -> ScopedFile {
        var kind = RecordingKind(format: second.format, isForRegia: false, take: id, standard: standard)
        guard case .drive(let drive, let name) = second.place else {
            return ScopedFile(own: try beginOnPhone(galleryCopy: true, kind, isMain: false))
        }
        let file = try drives.newFile(on: drive, extension: "MOV")
        kind.drive = DriveFile(driveName: name, fileName: file.url.lastPathComponent)
        let new = try store.begin(at: now(), galleryCopy: false, kind: kind).id
        begun.add(.init(id: new, isMain: false, isOnDrive: true), at: file.url)
        return file
    }

    func located(_ file: ScopedFile) {
        if let id = begun.file(at: file.url)?.id { store.located(id, at: file) }
    }

    /// Why the drive cannot take more.
    func trouble(_ second: TakePlan.Second) -> SecondFile.StopCause? {
        guard case .drive(let id, _) = second.place else { return nil }
        guard let drive = drives.drive(id) else { return .disconnected }
        return drive.fitness == .full ? .full : nil
    }

    func volume(_ second: TakePlan.Second, at file: URL) -> DriveVolume? {
        second.isOnDrive ? drives.volume(at: file) : nil
    }

    /// Writes down what iOS said of the file on the drive.
    func failed(
        _ second: TakePlan.Second, _ stage: DriveFailure.Stage, _ error: (any Error)?, at file: URL?, size: String,
        fps: Int
    ) {
        guard second.isOnDrive else { return }
        DriveFailureLog(folder: store.root).add(
            DriveFailure(
                date: now(), work: .take, stage: stage, causes: error.map(ErrorCause.chain) ?? [],
                format: second.format, size: size, fps: fps, volume: file.flatMap(drives.volume)))
    }

    /// The files on the phone that nobody has judged yet.
    /// - Parameter isSecondClosed: false = the second one is still being
    ///   written, and nobody may.
    func unsettledOnPhone(isSecondClosed: Bool = true) -> [UUID] {
        begun.all.filter { !$0.isOnDrive && (isSecondClosed || $0.isMain) && store.unsettled.contains($0.id) }.map(\.id)
    }

    /// Writes down how the files on the drive ended. Those on the phone are
    /// `CameraController`'s.
    func settle(_ outcomes: [SegmentedRecorder.Outcome]) async {
        for outcome in outcomes {
            guard let id = begun.file(at: outcome.url)?.id else { continue }
            switch outcome.result {
            case .success: try? store.finish(id)
            case .failure(MovieWriterError.empty): store.discardEmpty(id)
            case .failure: break
            }
        }
        for file in begun.all where file.isOnDrive && store.unsettled.contains(file.id) {
            _ = await store.recoverFailed(file.id)
        }
    }

    private struct File {
        var id: UUID
        var isMain: Bool
        var isOnDrive: Bool
    }

    /// The recordings begun, by path: on a drive, the one iOS gave.
    private final class Begun: @unchecked Sendable {
        // @unchecked: touched only under `lock`.
        private let lock = NSLock()
        private var files: [URL: File] = [:]
        func add(_ file: File, at url: URL) { lock.withLock { files[url] = file } }
        func file(at url: URL) -> File? { lock.withLock { files[url] } }
        var all: [File] { lock.withLock { Array(files.values) } }
    }
}
