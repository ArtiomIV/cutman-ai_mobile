import CoreGraphics
import Foundation
import Observation

/// «Video sul supporto»: the videos the app recorded on the drive that is
/// connected now. It shows, opens and deletes these and nothing else.
@MainActor
@Observable
public final class DriveShelf {
    /// `nil` = not looked at yet.
    public private(set) var videos: [DriveVideo]?
    public private(set) var pictures: [UUID: CGImage] = [:]
    /// The files being deleted: how many are done, and of how many.
    public private(set) var deleting: (done: Int, of: Int)?

    @ObservationIgnored private let storage: TakeStorage
    @ObservationIgnored private let files: DriveVideoFiles
    /// The camera records, or is about to: the drive and the phone are its own.
    @ObservationIgnored private let isRecording: @MainActor () -> Bool
    @ObservationIgnored private var marks: [UUID: DriveFileMark] = [:]
    @ObservationIgnored private var isShown = false
    /// An answer of before is not taken.
    @ObservationIgnored private var question = 0
    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private var again: Task<Void, Never>?
    /// They have no picture: not tried again while the page is open.
    @ObservationIgnored private var blank: Set<UUID> = []
    /// Being watched: the drive reads this one only.
    @ObservationIgnored private var isWatched = false

    static let pictureSide = 400.0

    /// - Parameter pictures: where they are kept; iOS may empty it.
    public convenience init(
        store: RecordingStore, storage: TakeStorage, drives: any DriveProviding, pictures: URL,
        isRecording: @escaping @MainActor () -> Bool
    ) {
        self.init(
            storage: storage,
            files: DriveVideoFiles(store: store, notes: DriveVideoNotes(folder: store.root, pictures: pictures), drives: drives),
            isRecording: isRecording)
    }

    init(storage: TakeStorage, files: DriveVideoFiles, isRecording: @escaping @MainActor () -> Bool) {
        self.storage = storage
        self.files = files
        self.isRecording = isRecording
        storage.driveFileClosed = { [weak self] in Task { await self?.fileOnDriveClosed() } }
    }

    /// How many are on the drive now; `nil` = not known.
    public var onDrive: Int? { videos?.count { !$0.isOnlyNote } }

    /// The videos on the drive now.
    public var bytes: Int64 { (videos ?? []).filter { !$0.isOnlyNote }.reduce(0) { $0 + ($1.bytes ?? 0) } }

    private func fileOnDriveClosed() async {
        await judgeCut()
        let files = files
        await Blocking.run { files.rememberNew() }
    }

    /// A file its writer could not close is looked at as after a crash. One
    /// still being closed is not among them.
    private func judgeCut() async {
        guard files.store.hasCutOnDrive, !isRecording() else { return }
        await storage.useVideos(isUrgent: false)
        defer { storage.videosDone() }
        // One may have begun meanwhile.
        if !isRecording() { _ = await files.store.recoverFromDrives() }
    }

    // MARK: - The page

    public func open() async {
        isShown = true
        blank = []
        storage.refresh()
        await refresh()
    }

    /// Nothing goes on for a page that is closed.
    public func close() {
        isShown = false
        again?.cancel()
        looking?.cancel()
        pictures = [:]
    }

    /// Only how many there are, for the row that opens the page: no picture.
    public func count() async {
        guard !isShown else { return }
        await look()
    }

    /// Looks again: a drive came or went, a recording began or ended.
    public func refresh() async {
        guard isShown else { return }
        await look()
    }

    private func look() async {
        // It looks again when it is done.
        guard deleting == nil else { return }
        question += 1
        again?.cancel()
        looking?.cancel()
        guard !isRecording() else { return }
        guard !storage.drives.isEmpty else { return empty() }
        let (now, wasShown, files) = (question, isShown, files)
        await judgeCut()
        guard now == question else { return }
        let listing = await Blocking.run { files.list() }
        guard now == question, isShown == wasShown, deleting == nil else { return }
        guard let listing else { return empty() }
        take(listing)
        // One still being closed, or looked at after a crash: soon it is free.
        if isShown, listing.videos.contains(where: { if case .inUse = $0.state { true } else { false } }) {
            again = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { await self?.refresh() }
            }
        }
    }

    /// Nothing is known of a drive that is not here.
    private func empty() { (videos, marks, pictures, blank) = (nil, [:], [:], []) }

    private func take(_ listing: DriveVideoFiles.Listing) {
        marks = listing.marks
        if videos != listing.videos { videos = listing.videos }
        pictures = pictures.filter { listing.marks[$0.key] != nil }
        lookAtThem()
    }

    // MARK: - Pictures

    /// One at a time, the newest first: a drive reads one movie well and ten
    /// badly.
    private func lookAtThem() {
        looking?.cancel()
        let earlier = looking
        looking = Task { [weak self] in
            await earlier?.value
            await self?.lookAtEach()
        }
    }

    private func lookAtEach() async {
        guard !Task.isCancelled, nextWithoutPicture() != nil else { return }
        await storage.useVideos(isUrgent: false)
        defer { storage.videosDone() }
        while !Task.isCancelled, let video = nextWithoutPicture() { await look(at: video) }
    }

    private func nextWithoutPicture() -> DriveVideo? {
        guard isShown, !isWatched, !isRecording(), deleting == nil else { return nil }
        return videos?.first { $0.state == .ready && pictures[$0.id] == nil && !blank.contains($0.id) }
    }

    private func look(at video: DriveVideo) async {
        let (files, id) = (files, video.id)
        if video.seconds != nil, let known = await Blocking.run({ files.notes.image(id) }) {
            if !Task.isCancelled { pictures[id] = known }
            return
        }
        guard case .success(let file) = await Blocking.run({ files.read(id) }) else {
            blank.insert(id)
            return
        }
        let found = await DriveVideoFiles.look(at: file.url, side: Self.pictureSide)
        await Blocking.run {
            file.close()
            guard let found else { return }
            files.notes.keep(found.image, of: id)
            files.notes.change { $0[id]?.seconds = found.seconds }
        }
        guard !Task.isCancelled else { return }
        guard let found, let index = videos?.firstIndex(where: { $0.id == id }) else {
            blank.insert(id)
            return
        }
        pictures[id] = found.image
        videos?[index].seconds = found.seconds
    }

    // MARK: - One video

    /// To play it from where it is. Whoever asks closes it.
    public func file(of id: UUID) async -> Result<ScopedFile, DriveRefusal> {
        guard !isRecording() else { return .failure(.recording) }
        let wasWatched = isWatched
        isWatched = true
        looking?.cancel()
        // First: `fileClosed` may come while it waits.
        if !wasWatched { await storage.useVideos(isUrgent: true) }
        await looking?.value
        let files = files
        return await Blocking.run { files.read(id) }
    }

    /// Whatever `file(of:)` answered: the pictures go on.
    public func fileClosed() {
        if isWatched { storage.videosDone() }
        isWatched = false
        lookAtThem()
    }

    /// Why one that is open cannot be read any more; `nil` = the drive has it.
    public func trouble(of id: UUID) async -> DriveRefusal? {
        let files = files
        return await Blocking.run {
            switch files.read(id) {
            case .success(let file):
                file.close()
                return nil
            case .failure(let why): return why
            }
        }
    }

    /// - Parameter isInGallery: whether Photos has the video of this identifier.
    public func copies(of videos: [DriveVideo], isInGallery: (String) -> Bool) -> DriveCopies {
        files.store.copies(ofTakesOf: videos.map(\.id), isInGallery: isInGallery)
    }

    /// Out of the list, and nothing on the drive is touched.
    public func forget(_ id: UUID) {
        guard let video = videos?.first(where: { $0.id == id }), video.isOnlyNote else { return }
        files.store.forgetDriveFile(id)
        files.notes.forget(id)
        videos?.removeAll { $0.id == id }
    }

    // MARK: - Deleting

    /// One file after the other, only what is in the list and still the same.
    /// What cannot go stays, and the others go all the same.
    public func delete(_ ids: [UUID]) async -> DriveDeletion {
        var result = DriveDeletion()
        guard deleting == nil else { return result }
        let (chosen, marks) = ((videos ?? []).filter { ids.contains($0.id) }, marks)
        deleting = (0, chosen.count)
        // Not the list of before under what is being deleted.
        question += 1
        again?.cancel()
        looking?.cancel()
        await looking?.value
        await storage.useVideos(isUrgent: true)
        for (index, video) in chosen.enumerated() {
            if let why = await delete(video, marks[video.id]) {
                result.kept.append(.init(video: video, why: why))
            } else {
                result.deleted.append(video)
                videos?.removeAll { $0.id == video.id }
                pictures[video.id] = nil
            }
            deleting = (index + 1, chosen.count)
        }
        deleting = nil
        storage.videosDone()
        storage.refresh()
        await refresh()
        return result
    }

    private func delete(_ video: DriveVideo, _ mark: DriveFileMark?) async -> DriveRefusal? {
        guard !isRecording() else { return .recording }
        if case .inUse(let use) = video.state { return .inUse(use) }
        guard !storage.drives.isEmpty else { return .disconnected }
        guard video.isDeletable, let mark else { return video.state == .gone ? .gone : .changed }
        let files = files
        return await Blocking.run { files.delete(video.id, mark) }
    }
}

#if DEBUG
    extension RecordingStore {
        /// For the fixtures and the tests of the app: as a take does when its
        /// file is there.
        public func pretend(_ id: UUID, isAt file: ScopedFile) { located(id, at: file) }
    }
#endif
