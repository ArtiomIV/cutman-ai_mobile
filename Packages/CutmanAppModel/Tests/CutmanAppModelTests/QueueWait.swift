import Foundation
import Testing

/// A busy Mac is slow, not wrong: what must happen is waited for this long.
private let patience = Duration.seconds(20)

/// Waits until it is so.
@MainActor
func eventually(
    _ what: Comment, sourceLocation: SourceLocation = #_sourceLocation, _ isSo: () async throws -> Bool
) async throws {
    let end = ContinuousClock.now + patience
    while try await !isSo(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(5)) }
    #expect(try await isSo(), what, sourceLocation: sourceLocation)
}

/// The queue of a phone in the tests of «Invio automatico».
@MainActor
protocol QueueOwner {
    func queue() async throws -> Set<String>
}

extension QueueOwner {
    /// Exactly this, now.
    func expectQueue(
        _ wanted: Set<String>, _ why: String = "", sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let now = try await queue()
        #expect(now == wanted, "\(why) in the queue: \(now.sorted())", sourceLocation: sourceLocation)
    }

    /// What the watcher brings comes when it comes; once it is all there, a
    /// little longer for what must NOT come. That one is never waited for: seen
    /// once, it is a failure.
    func settles(on wanted: Set<String>, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let end = ContinuousClock.now + patience
        var now = try await queue()
        while now != wanted, now.isSubset(of: wanted), ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(5))
            now = try await queue()
        }
        if now == wanted {
            try await Task.sleep(for: .milliseconds(120))
            now = try await queue()
        }
        #expect(now == wanted, "in the queue: \(now.sorted())", sourceLocation: sourceLocation)
    }
}
