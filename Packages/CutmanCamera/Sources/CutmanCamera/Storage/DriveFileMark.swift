import Foundation

/// By what a file on a drive is known again. The number a file has on its disk
/// is not here: exFAT and FAT have none, iOS makes it up at every connection.
struct DriveFileMark: Codable, Sendable, Equatable {
    var name: String
    var bytes: Int64
    /// Seconds since 1970.
    var created: Double

    init(name: String, bytes: Int64, created: Double) {
        (self.name, self.bytes, self.created) = (name, bytes, created)
    }

    /// `nil` = nothing there, or a folder, or a link: never a file of ours.
    init?(of url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        self.init(
            name: url.lastPathComponent, bytes: Int64(info.st_size),
            created: Double(info.st_birthtimespec.tv_sec) + Double(info.st_birthtimespec.tv_nsec) / 1e9)
    }

    /// The same file as when `earlier` was taken.
    func isSame(as earlier: DriveFileMark) -> Bool {
        name == earlier.name && bytes == earlier.bytes && Self.isSameTime(created, earlier.created)
    }

    /// Nobody has seen the file since it was recorded: it was made as the
    /// recording began, and no other can have its name from that moment on.
    /// - Parameter patience: a slow drive takes its time to open one.
    func isOf(_ drive: DriveFile, startedAt: Date, patience: Double = 60) -> Bool {
        name == drive.fileName && (-2...patience).contains(created - startedAt.timeIntervalSince1970)
    }

    /// FAT keeps it to 2 seconds, and in the time of the clock on the wall:
    /// with the summer time, or in another country, the same file moves by
    /// whole quarters of an hour.
    private static func isSameTime(_ one: Double, _ other: Double) -> Bool {
        let apart = abs(one - other), quarter = 900.0
        return abs(apart - (apart / quarter).rounded() * quarter) <= 2 && apart <= 26 * 3600
    }
}
