import Foundation
import Testing

/// A real file system in a file: what a folder cannot pretend to be.
final class DiskImage {
    enum Format: String {
        case exFAT = "ExFAT"
        case fat32 = "MS-DOS FAT32"
    }

    struct Failed: Error { var words: String }

    let folder: URL
    private let place = FileManager.default.temporaryDirectory.appendingPathComponent("image-\(UUID().uuidString)")

    init(_ format: Format, megabytes: Int, isReadOnly: Bool = false) throws {
        folder = place.appendingPathComponent("mount")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let image = place.appendingPathComponent("disk.dmg").path
        try Self.hdiutil(["create", "-size", "\(megabytes)m", "-fs", format.rawValue, "-volname", "TEST", image])
        try Self.hdiutil(
            ["attach", image, "-nobrowse", "-mountpoint", folder.path] + (isReadOnly ? ["-readonly"] : []))
    }

    /// At the end of the test. Not in `deinit`: optimized, it comes after the
    /// last use of the image, in the middle of the test.
    func eject() {
        try? Self.hdiutil(["detach", folder.path, "-force"])
        // Never what is mounted, should it still be.
        if rmdir(folder.path) == 0 { try? FileManager.default.removeItem(at: place) }
    }

    private static func hdiutil(_ arguments: [String]) throws {
        let (process, words) = (Process(), Pipe())
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardOutput = words
        process.standardError = words
        try process.run()
        let said = words.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failed(words: String(decoding: said, as: UTF8.self)) }
    }
}
