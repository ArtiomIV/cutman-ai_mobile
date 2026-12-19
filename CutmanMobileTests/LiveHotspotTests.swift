import Foundation
import NetworkExtension
import Testing

@testable import CutmanMobile

/// When the app stops asking iOS to join the hotspot by itself (T16.22).
@Suite("Hotspot: when joining by itself is never possible")
struct LiveHotspotTests {
    private func hotspotError(_ code: NEHotspotConfigurationError) -> NSError {
        NSError(domain: NEHotspotConfigurationErrorDomain, code: code.rawValue)
    }

    @Test("an error outside the framework's domain (the missing entitlement): never again")
    func otherDomain() {
        var memory = LiveHotspotJoining.UnavailableMemory()
        memory.note(NSError(domain: "NEConfigurationErrorDomain", code: 10))
        #expect(memory.unavailable)
    }

    @Test("internal twice in a row: never again; once, or broken by another answer: asked again")
    func internalTwice() {
        var memory = LiveHotspotJoining.UnavailableMemory()
        memory.note(hotspotError(.internal))
        #expect(!memory.unavailable)
        memory.note(hotspotError(.userDenied))
        memory.note(hotspotError(.internal))
        #expect(!memory.unavailable, "not in a row")
        memory.note(nil)
        memory.note(hotspotError(.internal))
        #expect(!memory.unavailable)
        memory.note(hotspotError(.internal))
        #expect(memory.unavailable)
        memory.note(nil)
        #expect(memory.unavailable, "for the rest of the process")
    }

    @Test("the user's no, a wrong password, already on it: never a reason to stop asking")
    func ordinaryAnswers() {
        var memory = LiveHotspotJoining.UnavailableMemory()
        for code in [NEHotspotConfigurationError.userDenied, .invalidWPAPassphrase, .alreadyAssociated, .pending] {
            memory.note(hotspotError(code))
        }
        #expect(!memory.unavailable)
        #expect(LiveHotspotJoining.outcome(hotspotError(.alreadyAssociated)) == .joined)
        #expect(LiveHotspotJoining.outcome(hotspotError(.internal)) == .failed)
        #expect(LiveHotspotJoining.outcome(nil) == .joined)
    }
}
