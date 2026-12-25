import Foundation

/// A file of ours on somebody's drive, made to try it and deleted. Only what
/// is still that file is ever deleted. One left by a killed app goes at the
/// next use: `notes`, on the phone, says which file it was.
struct DriveScratch: Sendable {
    /// Marks our files: iOS chooses the name, we only the extension.
    static let fileExtension = "CTM"

    let drives: any DriveProviding
    let notes: URL
    /// No file of ours is bigger.
    var maxBytes: Int64

    struct Note: Codable, Equatable {
        var name: String
        var created: Double
        var bookmark: Data?
    }

    enum Removal {
        case gone
        /// Another file, a folder, or not sure: it stays.
        case notOurs
        /// Its drive is away, or does not delete.
        case unreachable
    }

    /// Creates `file`, empty, and writes it down.
    func make(_ file: ScopedFile) throws -> Note {
        // Never over a file that is already there.
        try Data().write(to: file.url, options: .withoutOverwriting)
        guard let made = Self.look(at: file.url) else { throw DriveError.missing }
        let note = Note(name: file.url.lastPathComponent, created: Self.created(made), bookmark: file.bookmark())
        if note.bookmark != nil { save(saved + [note]) }
        return note
    }

    /// Pulled out meanwhile: the note stays, for when it comes back.
    @discardableResult
    func remove(_ file: ScopedFile, _ note: Note) -> Removal {
        let removal = remove(file.url, note)
        if removal != .unreachable { save(saved.filter { $0 != note }) }
        return removal
    }

    /// What a killed app left on the drives that are here.
    func cleanUp() {
        save(
            saved.filter { note in
                guard let file = note.bookmark.flatMap(ScopedFile.resolve) else { return true }
                return remove(file.url, note) == .unreachable
            })
    }

    /// Name, kind, size and time of creation must all be those of the note.
    private func remove(_ url: URL, _ note: Note) -> Removal {
        guard let now = Self.look(at: url) else { return .unreachable }
        guard url.lastPathComponent == note.name, url.pathExtension == Self.fileExtension,
            now.st_mode & S_IFMT == S_IFREG, now.st_size <= maxBytes,
            // Some file systems keep it to 2 seconds.
            abs(Self.created(now) - note.created) <= 2
        else { return .notOurs }
        // Not `removeItem`, which empties folders: this one takes a file only.
        return unlink(url.path) == 0 ? .gone : .unreachable
    }

    /// The thing itself, not where a link leads.
    private static func look(at url: URL) -> stat? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? info : nil
    }

    private static func created(_ info: stat) -> Double {
        Double(info.st_birthtimespec.tv_sec) + Double(info.st_birthtimespec.tv_nsec) / 1e9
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
