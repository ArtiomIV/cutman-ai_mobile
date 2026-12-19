import Foundation
import Testing

@testable import CutmanMobile

/// A background refresh as iOS would hand it (a `BGTask` cannot be made
/// outside iOS: a fake with the same two calls).
private final class FakeRefreshTask: RefreshTaskHandle, @unchecked Sendable {
    // @unchecked: every field is touched only under `lock`.
    private let lock = NSLock()
    private var expiration: (@Sendable () -> Void)?
    private var completions: [Bool] = []

    func setExpirationHandler(_ handler: @escaping @Sendable () -> Void) {
        lock.withLock { expiration = handler }
    }

    func setTaskCompleted(success: Bool) {
        lock.withLock { completions.append(success) }
    }

    func expire() {
        lock.withLock { expiration }?()
    }

    var completed: [Bool] { lock.withLock { completions } }
}

private actor Gate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var open = false

    func wait() async {
        guard !open else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        open = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

/// A `beginBackgroundTask` grant: `expire` is iOS saying the time is up.
@MainActor
private final class FakeGrant: WakeGrant {
    private var onExpiry: (@MainActor () -> Void)?
    private(set) var began = 0
    private(set) var ended = 0

    func begin(onExpiry: @escaping @MainActor () -> Void) {
        began += 1
        self.onExpiry = onExpiry
    }

    func end() {
        ended += 1
    }

    func expire() {
        onExpiry?()
    }
}

@MainActor
private final class Flag {
    var value = false
}

@MainActor
@Suite("The seconds after leaving the app (T16.13)")
struct WakeGrantTests {
    @Test("iOS says the time is up: the wake is cancelled and the grant ends")
    func expiryCancels() async {
        let grant = FakeGrant()
        let sawCancel = Flag()
        let ended = Flag()
        BackgroundWork.runInGrant(grant) {
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            sawCancel.value = true
            ended.value = true
        }
        #expect(grant.began == 1)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(!ended.value && grant.ended == 0)
        grant.expire()
        for _ in 0..<300 where !ended.value { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(sawCancel.value, "the cancel reached the work")
        #expect(grant.ended >= 1)
    }

    @Test("the work ends first: the grant ends with it, nothing cancelled")
    func workEnds() async {
        let grant = FakeGrant()
        let cancelled = Flag()
        let done = Flag()
        BackgroundWork.runInGrant(grant) {
            cancelled.value = Task.isCancelled
            done.value = true
        }
        for _ in 0..<300 where grant.ended == 0 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(done.value && !cancelled.value)
        #expect(grant.ended == 1)
    }
}

@Suite("Background refresh handler (T16.13)")
struct BackgroundWorkTests {
    private func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<300 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test("the work ends: the task is completed once, as a success")
    func completes() async {
        let task = FakeRefreshTask()
        BackgroundWork.run(task) {}
        await waitFor { !task.completed.isEmpty }
        #expect(task.completed == [true])
        task.expire()
        #expect(task.completed == [true], "never completed twice")
    }

    @Test("iOS says the time is up: completed at once as unfinished, and the late end changes nothing")
    func expires() async {
        let task = FakeRefreshTask()
        let gate = Gate()
        BackgroundWork.run(task) { await gate.wait() }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(task.completed.isEmpty)
        task.expire()
        #expect(task.completed == [false])
        await gate.release()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(task.completed == [false])
    }

    @Test("asked for no sooner than 15 minutes; iOS's completion handlers are never kept past 25 s")
    func bounds() {
        #expect(BackgroundWork.refreshAfter == 15 * 60)
        #expect(AppDelegate.eventsBound <= 25)
    }
}
