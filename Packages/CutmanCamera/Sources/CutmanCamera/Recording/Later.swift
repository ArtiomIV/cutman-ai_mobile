import Foundation

/// An answer that comes once, from any thread. Whoever waits may stop waiting:
/// what must answer may be a drive that never will.
final class Later<Value: Sendable>: @unchecked Sendable {
    // @unchecked: every member is touched only under `lock`.
    private let lock = NSLock()
    private var value: Value?
    private var waiting: [UUID: CheckedContinuation<Value?, Never>] = [:]

    /// The first answer counts.
    func set(_ new: Value) {
        let all = lock.withLock {
            guard value == nil else { return [CheckedContinuation<Value?, Never>]() }
            value = new
            defer { waiting = [:] }
            return Array(waiting.values)
        }
        all.forEach { $0.resume(returning: new) }
    }

    /// - Parameter seconds: `nil` = for as long as it takes.
    /// - Returns: `nil` = not in time, or cancelled.
    func get(within seconds: Double? = nil) async -> Value? {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let isKnown = lock.withLock {
                    // Read under the lock: `onCancel` may have come before.
                    guard value == nil, !Task.isCancelled else { return true }
                    waiting[id] = continuation
                    return false
                }
                if isKnown { return continuation.resume(returning: lock.withLock { value }) }
                guard let seconds else { return }
                DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { self.giveUp(id) }
            }
        } onCancel: {
            giveUp(id)
        }
    }

    private func giveUp(_ id: UUID) {
        lock.withLock { waiting.removeValue(forKey: id) }?.resume(returning: nil)
    }
}
