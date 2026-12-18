import CutmanProtocol
import Foundation

@testable import CutmanTransfer

// The seams between the tests and the coordinator: how to build one, how to
// let its scheduled steps run, how a transport event is made.

/// A scheduler the test drives: steps run only in `runAll`, earliest first,
/// on a virtual clock that jumps to each step's time (no real waiting).
final class ManualScheduler: StepScheduler, @unchecked Sendable {
    // @unchecked: every mutable field is touched only under `lock`.
    private struct Job {
        let due: Duration
        let order: Int
        let step: @Sendable () async -> Void
    }

    private let lock = NSLock()
    private var clock: Duration = .zero
    private var jobs: [Job] = []
    private var counter = 0
    private var requested: [Duration] = []

    var uptime: Duration { lock.withLock { clock } }

    /// Every delay asked for, in order (`.zero` included).
    var delays: [Duration] { lock.withLock { requested } }

    /// The delays above zero (the waits a real phone would sleep).
    var waits: [Duration] { delays.filter { $0 > .zero } }

    var pendingSteps: Int { lock.withLock { jobs.count } }

    func schedule(after delay: Duration, _ step: @escaping @Sendable () async -> Void) {
        lock.withLock {
            requested.append(delay)
            jobs.append(Job(due: clock + delay, order: counter, step: step))
            counter += 1
        }
    }

    /// Runs the earliest step only; `false` when none is pending.
    @discardableResult
    func runNext() async -> Bool {
        let next: Job? = lock.withLock {
            guard let index = jobs.indices.min(by: { (jobs[$0].due, jobs[$0].order) < (jobs[$1].due, jobs[$1].order) })
            else { return nil }
            let job = jobs.remove(at: index)
            clock = max(clock, job.due)
            return job
        }
        guard let next else { return false }
        await next.step()
        return true
    }

    /// Runs every step, including those the steps schedule (bounded, so a
    /// bug cannot loop forever).
    func runAll(limit: Int = 500) async {
        for _ in 0..<limit {
            guard await runNext() else { return }
        }
    }
}

extension TestEnvironment {
    func makeCoordinator(store: TransferStore, transport: FakePartTransport) -> TransferCoordinator {
        TransferCoordinator(
            store: store, server: regia, transport: transport, staging: staging,
            tokens: UploadTokenVault(store: keychain), freeSpace: freeSpace, scheduler: scheduler,
            configuration: configuration)
    }

    /// Lets every scheduled step run (status checks, resends, reopens).
    func settle() async {
        await scheduler.runAll()
    }

    /// Delivers what the transport holds and runs what follows, until
    /// nothing is left (bounded).
    func drive(_ transport: FakePartTransport) async {
        for _ in 0..<50 {
            await transport.deliverAll()
            await settle()
            if await transport.pending().isEmpty && scheduler.pendingSteps == 0 { return }
        }
    }
}

/// Waits until `condition` holds: a state the code under test reaches (a
/// caller queued in a lane…), checked every millisecond, never a fixed sleep.
/// The suite's time limit bounds it.
func waitUntil(_ condition: @Sendable () async -> Bool) async {
    while !(await condition()) {
        try? await Task.sleep(for: .milliseconds(1))
    }
}

/// The event the transport sends for `part`.
func partEvent(_ part: PartUpload, _ result: Result<PartReceived, PartFailure>) -> PartEvent {
    PartEvent(part: part, result: result)
}
