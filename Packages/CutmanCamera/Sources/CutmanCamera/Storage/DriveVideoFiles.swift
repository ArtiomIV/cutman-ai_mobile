import AVFoundation
import Foundation

/// The files behind the list: finds, reads and deletes them one at a time, and
/// only through the bookmark the app made when it recorded them. Everything
/// here may wait for the drive.
struct DriveVideoFiles: Sendable {
    let store: RecordingStore
    let notes: DriveVideoNotes
    let drives: any DriveProviding
    var open: @Sendable (Data) -> ScopedFile? = { ScopedFile.resolve($0) }
    /// A file only: it never empties a folder. - Returns: 0, or why not.
    var unlink: @Sendable (URL) -> Int32 = { Darwin.unlink($0.path) == 0 ? 0 : errno }

    enum Found {
        /// Its access is open, and to be closed.
        case ours(ScopedFile, DriveFileMark)
        case missing
        case changed
    }

    func find(_ item: StoredRecording) -> Found {
        guard let drive = item.kind.drive, let file = drive.bookmark.flatMap(open) else { return .missing }
        guard let mark = DriveFileMark(of: file.url),
            notes[item.id].map({ mark.isSame(as: $0.mark) }) ?? mark.isOf(drive, startedAt: item.startedAt)
        else {
            let isThere = FileManager.default.fileExists(atPath: file.url.path)
            file.close()
            return isThere ? .changed : .missing
        }
        return .ours(file, mark)
    }

    private func use(_ item: StoredRecording) -> DriveVideo.Use? {
        if item.state == .recording { return store.unsettled.contains(item.id) ? .writing : .checking }
        return item.kind.standard == nil ? nil : .makingStandard
    }

    // MARK: - The list

    struct Listing: Sendable {
        /// The newest first.
        var videos: [DriveVideo] = []
        /// Of the files that are there: what the operator chooses from.
        var marks: [UUID: DriveFileMark] = [:]
    }

    /// - Returns: `nil` = there is no drive, or it went meanwhile: what was not
    ///   found then is not «gone».
    func list() -> Listing? {
        let here = drives.drives
        let listing = list(on: here)
        return !here.isEmpty && drives.drives.map(\.id) == here.map(\.id) ? listing : nil
    }

    /// Those of the drives connected now. No movie is opened.
    func list(on here: [ExternalDrive]) -> Listing {
        var listing = Listing()
        var seen: [UUID: DriveVideoNotes.Note] = [:]
        for item in store.everything.reversed() {
            guard let drive = item.kind.drive, drive.bookmark != nil else { continue }
            var video = DriveVideo(
                id: item.id, driveName: drive.driveName, fileName: drive.fileName, startedAt: item.startedAt,
                format: item.kind.format, bytes: notes[item.id]?.mark.bytes, seconds: notes[item.id]?.seconds,
                state: .gone)
            switch find(item) {
            case .ours(let file, let mark):
                file.close()
                video.bytes = mark.bytes
                video.state = use(item).map { .inUse($0) } ?? (item.state == .broken ? .unplayable : .ready)
                listing.marks[item.id] = mark
                // Still growing: known when it is closed.
                if item.state != .recording {
                    seen[item.id] = .init(mark: notes[item.id]?.mark ?? mark, driveID: Self.drive(of: drive, in: here)?.id)
                }
            case .changed: video.state = .changed
            case .missing:
                // One of another drive is not «gone».
                guard isExpected(item, on: here) else { continue }
            }
            listing.videos.append(video)
        }
        remember(seen)
        return listing
    }

    private static func drive(of file: DriveFile, in here: [ExternalDrive]) -> ExternalDrive? {
        if here.count == 1 { return here.first }
        let same = here.filter { $0.name == file.driveName }
        return same.count == 1 ? same.first : nil
    }

    private func isExpected(_ item: StoredRecording, on here: [ExternalDrive]) -> Bool {
        if let id = notes[item.id]?.driveID { return here.contains { $0.id == id } }
        return here.contains { $0.name == item.kind.drive?.driveName }
    }

    private func remember(_ seen: [UUID: DriveVideoNotes.Note]) {
        notes.change { notes in
            for (id, note) in seen {
                var note = note
                note.driveID = note.driveID ?? notes[id]?.driveID
                note.seconds = notes[id]?.seconds
                notes[id] = note
            }
        }
    }

    /// Right after a recording: what is on the drive now is what it made.
    func rememberNew() {
        let here = drives.drives
        var seen: [UUID: DriveVideoNotes.Note] = [:]
        for item in store.originals where item.state == .finished && notes[item.id] == nil {
            guard let drive = item.kind.drive, case .ours(let file, let mark) = find(item) else { continue }
            file.close()
            seen[item.id] = .init(mark: mark, driveID: Self.drive(of: drive, in: here)?.id)
        }
        remember(seen)
    }

    // MARK: - One file

    /// To read it. The caller closes it.
    func read(_ id: UUID) -> Result<ScopedFile, DriveRefusal> {
        guard let item = store.recording(id) else { return .failure(.gone) }
        if let use = use(item) { return .failure(.inUse(use)) }
        switch find(item) {
        case .ours(let file, _): return .success(file)
        case .missing: return .failure(missing(item))
        case .changed: return .failure(.changed)
        }
    }

    /// Asked now: the list may be of before the drive went.
    private func missing(_ item: StoredRecording) -> DriveRefusal {
        isExpected(item, on: drives.drives) ? .gone : .disconnected
    }

    /// Deletes this file and no other: everything known of it is looked at
    /// again right before.
    /// - Parameter chosen: the file as the operator saw it in the list.
    /// - Returns: why it is still there.
    func delete(_ id: UUID, _ chosen: DriveFileMark) -> DriveRefusal? {
        guard let item = store.recording(id), item.kind.drive != nil else { return .gone }
        if let use = use(item) { return .inUse(use) }
        switch find(item) {
        case .missing: return missing(item)
        case .changed: return .changed
        case .ours(let file, let mark):
            defer { file.close() }
            guard mark == chosen else { return .changed }
            let error = unlink(file.url)
            guard error != 0 else {
                store.forgetDriveFile(id)
                notes.forget(id)
                return nil
            }
            guard error != ENOENT, isExpected(item, on: drives.drives) else { return missing(item) }
            let cause = NSError(domain: NSPOSIXErrorDomain, code: Int(error))
            DriveFailureLog(folder: store.root).add(
                DriveFailure(
                    work: .delete, stage: .delete, causes: ErrorCause.chain(cause), format: item.kind.format,
                    volume: drives.volume(at: file.url)))
            return [EROFS, EACCES, EPERM].contains(error) ? .notAllowed : .failed
        }
    }

    // MARK: - A picture

    /// The first one of the movie, upright, and how long this is.
    static func look(at url: URL, side: Double) async -> (image: CGImage, seconds: Double)? {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration), duration.isNumeric, !Task.isCancelled else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: side, height: side)
        let box = Unchecked(generator)
        let image = await withTaskCancellationHandler {
            try? await box.value.image(at: .zero).image
        } onCancel: {
            box.value.cancelAllCGImageGeneration()
        }
        return image.map { ($0, duration.seconds) }
    }
}

extension RecordingStore {
    /// The note about a file on a drive goes: the file is not there any more, or
    /// is not ours. What the phone has of the same take stays.
    func forgetDriveFile(_ id: UUID) {
        guard recording(id)?.kind.drive != nil, !hasMovie(id) else { return }
        discardEmpty(id)
    }

    /// The small notes stay when a movie is deleted: each one is looked for.
    func copies(ofTakesOf ids: [UUID], isInGallery: (String) -> Bool) -> DriveCopies {
        var copies = DriveCopies()
        for id in ids {
            let take = recording(id)?.kind.take
            let standards = forRegia.filter { take != nil && $0.kind.take == take && $0.id != id }
            let areThere = standards.allSatisfy { standard in
                guard standard.state == .finished else { return false }
                if standard.delivered || hasMovie(standard.id) { return true }
                if case .saved(let copy) = standard.gallery { return isInGallery(copy) }
                return false
            }
            if standards.isEmpty || !areThere {
                copies.nowhere += 1
                continue
            }
            if standards.contains(where: { !$0.delivered && hasMovie($0.id) }) { copies.toSend += 1 }
            if standards.contains(where: \.delivered) { copies.inRegia += 1 }
        }
        return copies
    }
}
