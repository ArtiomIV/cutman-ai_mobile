import Foundation
import Testing

/// Waits for something that happens by itself.
func until(isolation: isolated (any Actor)? = #isolation, _ seconds: Double = 20, _ isTrue: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(seconds)
    while !isTrue(), Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
    #expect(isTrue())
}
