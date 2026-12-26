import AVFoundation
import Foundation

/// One recording of the camera, as kept next to its file.
public struct StoredRecording: Codable, Sendable, Equatable, Identifiable {
    public enum State: String, Codable, Sendable {
        /// Being written, or left like this by a crash.
        case recording
        case finished
        /// Nothing in it can be played. Kept: it is not ours to delete.
        case broken
    }

    public enum GalleryCopy: Codable, Sendable, Equatable {
        case off
        case wanted
        /// The copy's PhotoKit identifier. Written BEFORE the copy is
        /// confirmed, so that «Invio automatico» never sees a stranger.
        case started(localIdentifier: String)
        case saved(localIdentifier: String)
        case failed
    }

    public let id: UUID
    public let originalName: String
    public let startedAt: Date
    public var state: State
    public var gallery: GalleryCopy
    /// The regia confirmed it (its SHA-256).
    public var delivered = false
    public var kind = RecordingKind()

    /// The queue's reference to this recording.
    public var assetID: String { Self.assetPrefix + id.uuidString }
    /// What the regia sees: its own prefix, never one of the gallery's.
    public var recordingID: String { "cam1-" + id.uuidString }

    static let assetPrefix = "cam:"

    public static func id(assetID: String) -> UUID? {
        assetID.hasPrefix(assetPrefix) ? UUID(uuidString: String(assetID.dropFirst(assetPrefix.count))) : nil
    }

    public static func id(recordingID: String) -> UUID? {
        recordingID.hasPrefix("cam1-") ? UUID(uuidString: String(recordingID.dropFirst(5))) : nil
    }

    var copyIdentifier: String? {
        switch gallery {
        case .started(let id), .saved(let id): id
        case .off, .wanted, .failed: nil
        }
    }
}

extension StoredRecording {
    /// See `TolerantDecoding.swift`: a recording written by another version is
    /// never hidden. What cannot be read falls on the side that deletes
    /// nothing: an unknown state is kept and not sent, an unknown copy is one
    /// still to make, an unknown delivery did not happen.
    public init(from decoder: any Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        id = try saved.decode(UUID.self, forKey: .id)
        originalName = saved.tolerant(.originalName, "CUT.MOV")
        startedAt = saved.tolerant(.startedAt, .distantPast)
        state = saved.tolerant(.state, .broken)
        gallery = saved.tolerant(.gallery, .failed)
        delivered = saved.tolerant(.delivered, false)
        // Missing = of before there were others: the regia's.
        kind = saved.contains(.kind) ? saved.tolerant(.kind, RecordingKind(isForRegia: false)) : RecordingKind()
    }
}

public enum RecordingStoreError: Error, Sendable, Equatable {
    case notFound
}

/// The recordings on disk: `<id>.mov` and `<id>.json`. The files are the
/// truth: there is no database. The small `.json` stays after the movie is
/// gone, because the gallery copy must be recognised for ever.
public final class RecordingStore: @unchecked Sendable {
    // @unchecked: `items`, `active`, `lost` and `judged` are touched only under `lock`.
    public let root: URL
    private let lock = NSLock()
    private var items: [UUID: StoredRecording] = [:]
    /// Being written by this process.
    private var active: Set<UUID> = []
    private var lost: [StoredRecording] = []
    /// Being looked at by `recover` or `recoverFromDrives`.
    private var judged: Set<UUID> = []

    public init(root: URL) throws {
        self.root = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // Big, and already on their way elsewhere: never in the iCloud backup.
        var folder = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        for file in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                let item = try? JSONDecoder().decode(StoredRecording.self, from: data)
            else { continue }
            items[item.id] = item
        }
    }

    public func movieURL(_ id: UUID) -> URL {
        root.appendingPathComponent("\(id.uuidString).mov")
    }

    public func hasMovie(_ id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: movieURL(id).path)
    }

    /// All of them, oldest first: whose copies are made, and which movies fill
    /// the phone.
    public var everything: [StoredRecording] { sorted { _ in true } }

    /// The only ones the queue may take.
    public var forRegia: [StoredRecording] { sorted { $0.kind.isForRegia } }

    /// Those the operator keeps and the regia does not get.
    public var originals: [StoredRecording] { sorted { !$0.kind.isForRegia } }

    /// Files cut on a drive before they could be found again: `recover` says
    /// their names, and nothing else can be done with them.
    public var lostOnDrive: [StoredRecording] { lock.withLock { lost } }

    private func sorted(_ isWanted: (StoredRecording) -> Bool) -> [StoredRecording] {
        lock.withLock { items.values.filter(isWanted).sorted { $0.startedAt < $1.startedAt } }
    }

    public func recording(_ id: UUID) -> StoredRecording? {
        lock.withLock { items[id] }
    }

    /// The recording a gallery video is the copy of. For the copy of a Log it
    /// is the Standard of the same take, when there is one: that is what the
    /// regia gets.
    public func recording(copiedAs localIdentifier: String) -> StoredRecording? {
        lock.withLock {
            guard let copied = items.values.first(where: { $0.copyIdentifier == localIdentifier }) else { return nil }
            guard !copied.kind.isForRegia, let take = copied.kind.take else { return copied }
            return items.values.filter { $0.kind.isForRegia && $0.kind.take == take }
                .min { $0.startedAt < $1.startedAt } ?? copied
        }
    }

    /// The file the operator keeps whose gallery copy this is.
    public func original(copiedAs localIdentifier: String) -> StoredRecording? {
        lock.withLock { items.values.first { $0.copyIdentifier == localIdentifier && !$0.kind.isForRegia } }
    }

    // MARK: - A recording's life

    /// Written before the first frame: a crash leaves a trace to recover.
    public func begin(
        at date: Date, galleryCopy: Bool, kind: RecordingKind = RecordingKind(), timeZone: TimeZone = .current
    ) throws -> StoredRecording {
        let item = StoredRecording(
            id: UUID(), originalName: Self.name(date, timeZone: timeZone, suffix: kind.format.suffix), startedAt: date,
            state: .recording, gallery: galleryCopy ? .wanted : .off, kind: kind)
        try lock.withLock {
            try write(item)
            active.insert(item.id)
        }
        return item
    }

    /// Throws when it could not be written down (disk full). It is finished
    /// all the same: it goes to the regia now, and after a relaunch `recover`
    /// finds it again.
    public func finish(_ id: UUID) throws {
        try settle(id, .finished)
    }

    /// Begun by this process and not settled yet.
    var unsettled: Set<UUID> { lock.withLock { active } }

    private func settle(_ id: UUID, _ state: StoredRecording.State) throws {
        try lock.withLock {
            active.remove(id)
            guard var item = items[id] else { throw RecordingStoreError.notFound }
            item.state = state
            items[id] = item
            try write(item)
        }
    }

    /// Not one frame was written: no trace is kept.
    public func discardEmpty(_ id: UUID) {
        lock.withLock {
            active.remove(id)
            items[id] = nil
            try? FileManager.default.removeItem(at: movieURL(id))
            try? FileManager.default.removeItem(at: sidecar(id))
        }
    }

    /// At launch: what a crash left half-written on the phone becomes a normal
    /// recording, if it plays. Never waits for a drive.
    /// - Returns: the recovered ones, to say so.
    public func recover(
        isPlayable: @Sendable (URL) async -> Bool = RecordingStore.isPlayable
    ) async -> [StoredRecording] {
        var recovered: [StoredRecording] = []
        for item in claim({ $0.state == .recording && $0.kind.drive?.bookmark == nil }) {
            defer { release(item) }
            if item.kind.drive != nil {
                // Cut in its first moments: it may be there, and its name is
                // all there is.
                if let kept = try? change(item.id, { $0.state = .broken }) { lock.withLock { lost.append(kept) } }
            } else {
                let url = movieURL(item.id)
                let bytes = await Blocking.run { Self.size(url) } ?? 0
                if let kept = await judge(item, bytes, { await isPlayable(url) }) { recovered.append(kept) }
            }
        }
        return recovered
    }

    /// The same for the files cut on a drive, when one is connected. It takes
    /// as long as the drive does. Also those that did not play: a drive about
    /// to go answers badly for a good file.
    public func recoverFromDrives(
        isPlayable: @Sendable (URL) async -> Bool = RecordingStore.isPlayable
    ) async -> [StoredRecording] {
        var recovered: [StoredRecording] = []
        for item in claim({ $0.state != .finished && $0.kind.drive?.bookmark != nil }) {
            defer { release(item) }
            // Its drive is not here: looked at again another time.
            guard let bookmark = item.kind.drive?.bookmark,
                let file = await Blocking.run({ ScopedFile.resolve(bookmark) })
            else { continue }
            let url = file.url
            let playable = await isPlayable(url)
            // Pulled out meanwhile: nothing is known of it.
            if let bytes = await Blocking.run({ Self.size(url) }), let kept = await judge(item, bytes, { playable }) {
                recovered.append(kept)
            }
            await Blocking.run { file.close() }
        }
        return recovered
    }

    /// On a drive there is a file nobody writes nor has judged: cut by a crash,
    /// or by a writer that could not close it.
    var hasCutOnDrive: Bool {
        lock.withLock {
            items.values.contains {
                $0.state == .recording && $0.kind.drive?.bookmark != nil && !active.contains($0.id)
                    && !judged.contains($0.id)
            }
        }
    }

    /// Those nobody writes nor judges now, oldest first.
    private func claim(_ isWanted: (StoredRecording) -> Bool) -> [StoredRecording] {
        lock.withLock {
            let mine = items.values.filter {
                isWanted($0) && !active.contains($0.id) && !judged.contains($0.id)
            }
            judged.formUnion(mine.map(\.id))
            return mine.sorted { $0.startedAt < $1.startedAt }
        }
    }

    private func release(_ item: StoredRecording) { lock.withLock { _ = judged.remove(item.id) } }

    /// - Returns: the recording, if it plays. Never written = no trace.
    private func judge(
        _ item: StoredRecording, _ bytes: Int64, _ isPlayable: @Sendable () async -> Bool
    ) async -> StoredRecording? {
        guard bytes > 0 else {
            discardEmpty(item.id)
            return nil
        }
        let playable = await isPlayable()
        let settled = try? change(item.id) { $0.state = playable ? .finished : .broken }
        return playable ? settled : nil
    }

    /// A file that could not be closed: what is on disk is judged as after a
    /// crash. Never written = no trace.
    /// - Returns: its state now and its length; `nil` when nothing was there.
    func recoverFailed(
        _ id: UUID, playableSeconds: @Sendable (URL) async -> Double? = RecordingStore.playableSeconds
    ) async -> (state: StoredRecording.State, seconds: Double)? {
        // On a drive that may be gone: `recover` looks at it when it is back.
        guard recording(id)?.kind.drive == nil else {
            lock.withLock { _ = active.remove(id) }
            return nil
        }
        guard Self.size(movieURL(id)) ?? 0 > 0 else {
            discardEmpty(id)
            return nil
        }
        let seconds = await playableSeconds(movieURL(id))
        let state = seconds == nil ? StoredRecording.State.broken : .finished
        try? settle(id, state)
        return (state, seconds ?? 0)
    }

    /// `nil` = it is not there, or its drive does not say.
    private static func size(_ url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int64
    }

    public static let isPlayable: @Sendable (URL) async -> Bool = { await playableSeconds($0) != nil }

    /// `nil` = it cannot be played.
    static let playableSeconds: @Sendable (URL) async -> Double? = { url in
        guard let duration = try? await AVURLAsset(url: url).load(.duration), duration.isNumeric, duration.seconds > 0
        else { return nil }
        return duration.seconds
    }

    public func setGallery(_ id: UUID, _ copy: StoredRecording.GalleryCopy) throws {
        try change(id) { $0.gallery = copy }
    }

    // MARK: - Freeing the phone

    /// The regia has it. The movie goes, unless it is the only copy the
    /// operator asked for (a gallery copy still missing).
    public func markDelivered(_ id: UUID) throws {
        try change(id) { $0.delivered = true }
        freeIfSafe(id)
    }

    /// Deletes the movie when the regia has it and the gallery copy, if
    /// wanted, is there. One that is not for the regia: when the gallery has
    /// it. Called again after a late gallery copy.
    @discardableResult
    public func freeIfSafe(_ id: UUID) -> Bool {
        lock.withLock {
            guard let item = items[id], item.state == .finished, item.kind.standard == nil else { return false }
            switch item.gallery {
            case .off: guard item.delivered else { return false }
            case .saved: guard item.delivered || !item.kind.isForRegia else { return false }
            case .wanted, .started, .failed: return false
            }
            return removeMovie(id)
        }
    }

    /// Taken off the queue: the movie goes only if the gallery has it.
    @discardableResult
    public func freeIfInGallery(_ id: UUID) -> Bool {
        lock.withLock {
            guard let item = items[id], case .saved = item.gallery, item.kind.standard == nil else { return false }
            return removeMovie(id)
        }
    }

    /// Only after the operator said yes to losing it.
    public func deleteMovie(_ id: UUID) {
        lock.withLock { _ = removeMovie(id) }
    }

    // MARK: - The file on a drive

    /// Once the file exists on the drive: `file` is open.
    func located(_ id: UUID, at file: ScopedFile) {
        guard let bookmark = file.bookmark() else { return }
        _ = try? change(id) { $0.kind.drive?.bookmark = bookmark }
    }

    // MARK: - The Standard made after the stop

    /// Finished files that still owe the regia its Standard, oldest first.
    var owingStandard: [StoredRecording] { originals.filter { $0.state == .finished && $0.kind.standard != nil } }

    /// Where the Standard is written until it is whole: not a recording yet,
    /// for nobody.
    func unfinishedStandard(_ id: UUID, _ index: Int) -> URL {
        root.appendingPathComponent("\(id.uuidString)-\(index).making")
    }

    /// The whole Standard files of `id` become recordings for the regia. Can
    /// be cut at any point and called again: no file is lost or made twice.
    func adoptStandard(of id: UUID, files: Int, timeZone: TimeZone = .current) throws -> [StoredRecording] {
        // From here on the files are known to be whole.
        let source = try change(id) { item in
            if item.kind.standard?.made.isEmpty == true {
                item.kind.standard?.made = (0..<files).map { _ in UUID() }
            }
        }
        let made = source.kind.standard?.made ?? []
        for (index, new) in made.enumerated() {
            let unfinished = unfinishedStandard(id, index)
            if FileManager.default.fileExists(atPath: unfinished.path) {
                try FileManager.default.moveItem(at: unfinished, to: movieURL(new))
            }
            try lock.withLock {
                guard items[new] == nil else { return }
                try write(
                    StoredRecording(
                        id: new, originalName: Self.name(source.startedAt, timeZone: timeZone),
                        startedAt: source.startedAt, state: .finished, gallery: .off,
                        kind: RecordingKind(take: source.kind.take)))
            }
        }
        try change(id) { $0.kind.standard = nil }
        freeIfSafe(id)
        return made.compactMap(recording)
    }

    // MARK: -

    /// `CUT_20261223_213005.MOV`, in local time; `CUT_20261223_213005_LOG.MOV`,
    /// see `FileFormat.suffix`.
    static func name(_ date: Date, timeZone: TimeZone, suffix: String = "") -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "CUT_%04d%02d%02d_%02d%02d%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0,
            c.minute ?? 0, c.second ?? 0) + suffix + ".MOV"
    }

    private func sidecar(_ id: UUID) -> URL {
        root.appendingPathComponent("\(id.uuidString).json")
    }

    /// Under `lock`.
    private func write(_ item: StoredRecording) throws {
        try JSONEncoder().encode(item).write(to: sidecar(item.id), options: .atomic)
        items[item.id] = item
    }

    /// Under `lock`.
    private func removeMovie(_ id: UUID) -> Bool {
        (try? FileManager.default.removeItem(at: movieURL(id))) != nil
    }

    @discardableResult
    private func change(_ id: UUID, _ edit: (inout StoredRecording) -> Void) throws -> StoredRecording {
        try lock.withLock {
            guard var item = items[id] else { throw RecordingStoreError.notFound }
            edit(&item)
            try write(item)
            return item
        }
    }
}
