import Foundation
import Testing

@testable import CutmanAppModel

/// Counts the sleeps that ended because they were cancelled.
final class SleepLog: @unchecked Sendable {
    // @unchecked: every field is touched only under `lock`.
    private let lock = NSLock()
    private var started = 0
    private var cancelled = 0
    var starts: Int { lock.withLock { started } }
    var cancels: Int { lock.withLock { cancelled } }

    func sleep(_ duration: Duration) async {
        lock.withLock { started += 1 }
        try? await Task.sleep(for: duration)
        if Task.isCancelled { lock.withLock { cancelled += 1 } }
    }
}

@MainActor
@Suite("Wakeup: a wait ended early ends its sleep too", .timeLimit(.minutes(1)))
struct WakeupTests {
    @Test("a wake ends the wait at once and cancels its sleep")
    func wakeCancelsSleep() async {
        let wakeup = Wakeup()
        let log = SleepLog()
        let waiting = Task { await wakeup.wait(upTo: .seconds(3600), sleep: log.sleep) }
        while log.starts == 0 { await Task.yield() }
        wakeup.wake()
        await waiting.value
        for _ in 0..<1000 where log.cancels == 0 { try? await Task.sleep(for: .milliseconds(2)) }
        #expect(log.cancels == 1, "no hour-long sleep left behind")
    }

    @Test("a cancelled wait cancels its sleep")
    func cancelCancelsSleep() async {
        let wakeup = Wakeup()
        let log = SleepLog()
        let waiting = Task { await wakeup.wait(upTo: .seconds(3600), sleep: log.sleep) }
        while log.starts == 0 { await Task.yield() }
        waiting.cancel()
        await waiting.value
        for _ in 0..<1000 where log.cancels == 0 { try? await Task.sleep(for: .milliseconds(2)) }
        #expect(log.cancels == 1)
    }

    @Test("a wait that sleeps its time ends by itself; a wake before any wait is kept")
    func sleepsAndPending() async {
        let wakeup = Wakeup()
        let log = SleepLog()
        await wakeup.wait(upTo: .milliseconds(10), sleep: log.sleep)
        #expect(log.starts == 1 && log.cancels == 0)
        wakeup.wake()
        await wakeup.wait(upTo: .seconds(3600), sleep: log.sleep)
        #expect(log.starts == 1, "the kept wake returned at once, no sleep")
    }

    @Test("realSleep waits on the continuous clock and returns at once for zero or less")
    func realSleep() async {
        let clock = ContinuousClock()
        let start = clock.now
        await PairingFlow.realSleep(.milliseconds(30))
        #expect(clock.now - start >= .milliseconds(30))
        let again = clock.now
        await PairingFlow.realSleep(.zero)
        await PairingFlow.realSleep(.seconds(-1))
        #expect(clock.now - again < .milliseconds(20))
    }
}
