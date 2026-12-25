import Foundation

/// When a camera that did not start is tried again by itself: three times at
/// once, with longer and longer pauses, then every few seconds for as long as
/// it takes.
@MainActor
final class CameraRetry {
    var pauses: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2)]
    var slowPause = Duration.seconds(5)
    /// A camera that dies sooner than this has not really worked: it does not
    /// get the quick tries again.
    static let soundSeconds = 10.0

    private var used = 0
    private var workedSince: Date?
    private var waiting: Task<Void, Never>?

    /// The quick ones are over.
    private(set) var isSlow = false

    /// The quick tries again.
    func restart() {
        cancel()
        used = 0
        isSlow = false
    }

    func skipQuick() { used = pauses.count }

    func cancel() {
        waiting?.cancel()
        waiting = nil
        workedSince = nil
    }

    func works(since date: Date) { workedSince = date }

    /// - Returns: after how long.
    @discardableResult
    func next(at date: Date, _ work: @escaping @MainActor () async -> Void) -> Duration {
        if let workedSince, date.timeIntervalSince(workedSince) >= Self.soundSeconds { used = 0 }
        cancel()
        isSlow = used >= pauses.count
        let pause = isSlow ? slowPause : pauses[used]
        if !isSlow { used += 1 }
        waiting = Task {
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            await work()
        }
        return pause
    }
}
