import Foundation
import os

/// The life of the camera, line by line, for whoever looks for a fault later:
/// in a file that outlives the app, and in the log of iOS. Never the name of a
/// video, of a network, of a device or of a person.
public final class CameraJournal: @unchecked Sendable {
    // @unchecked: every `private var` belongs to `queue`.
    static let most = 300

    let file: URL
    private let queue = DispatchQueue(label: "cutman.camera.journal", qos: .utility)
    private let system = Logger(subsystem: Bundle.main.bundleIdentifier ?? "cutman", category: "camera")
    private var lines: [String]?
    /// While the same tries go on for ever: what they have said already.
    private var said: Set<String>?
    private var leftOut = 0
    private let clock: ISO8601DateFormatter

    /// - Parameter folder: the one of the recordings (`RecordingStore.root`).
    public init(folder: URL) {
        file = folder.appendingPathComponent("camera-journal.txt")
        clock = ISO8601DateFormatter()
        clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        clock.timeZone = .current
    }

    /// From any thread: it only leaves the line here.
    /// - Parameter detail: what is another every time (a duration).
    public func add(_ text: String, _ detail: String = "") {
        let date = Date()
        queue.async { self.write(text, detail, date) }
    }

    /// From here on a line that was said already is only counted.
    func hush() { queue.async { if self.said == nil { self.said = [] } } }

    func speak() {
        let date = Date()
        queue.async {
            self.said = nil
            guard self.leftOut > 0 else { return }
            let count = self.leftOut
            self.leftOut = 0
            self.write("the same lines again", "\(count) left out", date)
        }
    }

    public func text() async -> String {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.kept.joined(separator: "\n")) }
        }
    }

    private var kept: [String] {
        if let lines { return lines }
        let saved = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        return saved.split(separator: "\n").map(String.init)
    }

    private func write(_ text: String, _ detail: String, _ date: Date) {
        if let said, said.contains(text) {
            leftOut += 1
            return
        }
        said?.insert(text)
        let line = detail.isEmpty ? text : "\(text), \(detail)"
        system.notice("\(line, privacy: .public)")
        let all = Array((kept + ["\(clock.string(from: date)) \(line)"]).suffix(Self.most))
        lines = all
        try? Data(all.joined(separator: "\n").utf8).write(to: file, options: .atomic)
    }
}
