import Foundation

/// When a camera that did not start is tried again by itself: three times,
/// with longer and longer pauses.
@MainActor
final class CameraRetry {
    var pauses: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2)]
    /// A camera that dies sooner than this has not really worked: it does not
    /// get all the tries again.
    static let soundSeconds = 10.0

    private var used = 0
    private var workedSince: Date?
    private var waiting: Task<Void, Never>?

    /// All the tries again.
    func restart() {
        cancel()
        used = 0
    }

    func cancel() {
        waiting?.cancel()
        waiting = nil
        workedSince = nil
    }

    func works(since date: Date) { workedSince = date }

    /// - Returns: false when there are no more tries.
    func next(at date: Date, _ work: @escaping @MainActor () async -> Void) -> Bool {
        if let workedSince, date.timeIntervalSince(workedSince) >= Self.soundSeconds { used = 0 }
        cancel()
        guard used < pauses.count else { return false }
        let pause = pauses[used]
        used += 1
        waiting = Task {
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            await work()
        }
        return true
    }
}
