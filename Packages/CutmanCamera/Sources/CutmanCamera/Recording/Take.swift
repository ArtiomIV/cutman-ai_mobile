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
    private let id = UUID()
    private let onDrive = Begun()

    init(
        plan: TakePlan, store: RecordingStore, drives: any DriveProviding, settings: CameraSettings, rates: FormatRates,
        now: @escaping @Sendable () -> Date, secondStopped: @escaping @Sendable (SecondFile.Stop) -> Void
    ) {
        self.plan = plan
        self.store = store
        self.drives = drives
        self.now = now
        self.secondStopped = secondStopped
        standard =
            plan.makesStandardAfter ? StandardWork(settings: settings, bytesPerMinute: rates.standard) : nil
    }

    func newMain(_ main: TakePlan.Main) throws -> URL {
        let kind = RecordingKind(isForRegia: main.isForRegia, take: id)
        return store.movieURL(try store.begin(at: now(), galleryCopy: main.galleryCopy, kind: kind).id)
    }

    func newSecond(_ second: TakePlan.Second) throws -> ScopedFile {
        var kind = RecordingKind(format: second.format, isForRegia: false, take: id, standard: standard)
        guard case .drive(let drive, let name) = second.place else {
            return ScopedFile(own: store.movieURL(try store.begin(at: now(), galleryCopy: true, kind: kind).id))
        }
        let file = try drives.newFile(on: drive, extension: "MOV")
        kind.drive = DriveFile(driveName: name, fileName: file.url.lastPathComponent)
        onDrive.add(try store.begin(at: now(), galleryCopy: false, kind: kind).id, at: file.url)
        return file
    }

    func located(_ file: ScopedFile) {
        if let id = onDrive.id(at: file.url) { store.located(id, at: file) }
    }

    /// Why the drive cannot take more.
    func trouble(_ second: TakePlan.Second) -> SecondFile.StopCause? {
        guard case .drive(let id, _) = second.place else { return nil }
        guard let drive = drives.drive(id) else { return .disconnected }
        return drive.fitness == .full ? .full : nil
    }

    /// Writes down how the files on the drive ended. Those on the phone are
    /// `CameraController`'s.
    func settle(_ outcomes: [SegmentedRecorder.Outcome]) async {
        for outcome in outcomes {
            guard let id = onDrive.id(at: outcome.url) else { continue }
            switch outcome.result {
            case .success: try? store.finish(id)
            case .failure(MovieWriterError.empty): store.discardEmpty(id)
            case .failure: break
            }
        }
        for id in onDrive.ids where store.unsettled.contains(id) { _ = await store.recoverFailed(id) }
    }

    /// The recordings begun on the drive, by the path iOS gave.
    private final class Begun: @unchecked Sendable {
        // @unchecked: touched only under `lock`.
        private let lock = NSLock()
        private var files: [URL: UUID] = [:]
        func add(_ id: UUID, at url: URL) { lock.withLock { files[url] = id } }
        func id(at url: URL) -> UUID? { lock.withLock { files[url] } }
        var ids: [UUID] { lock.withLock { Array(files.values) } }
    }
}
