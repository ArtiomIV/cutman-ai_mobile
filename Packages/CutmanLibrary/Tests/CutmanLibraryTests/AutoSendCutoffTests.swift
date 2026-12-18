import Foundation
import Testing

@testable import CutmanLibrary

@Suite("AutoSendCutoff")
struct AutoSendCutoffTests {
    private let switchedOn = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("a video recorded after the switch is sent")
    func afterIsSent() {
        let cutoff = AutoSendCutoff(enabledAt: switchedOn)
        #expect(cutoff.allowsAutomaticSend(creationDate: switchedOn.addingTimeInterval(1)))
    }

    @Test("a video recorded at the same instant is sent")
    func sameInstantIsSent() {
        let cutoff = AutoSendCutoff(enabledAt: switchedOn)
        #expect(cutoff.allowsAutomaticSend(creationDate: switchedOn))
    }

    @Test("a video already in the library is never sent automatically")
    func beforeIsNotSent() {
        let cutoff = AutoSendCutoff(enabledAt: switchedOn)
        #expect(!cutoff.allowsAutomaticSend(creationDate: switchedOn.addingTimeInterval(-1)))
        #expect(!cutoff.allowsAutomaticSend(creationDate: .distantPast))
    }

    @Test("a video without a creation date is never sent automatically")
    func missingDateIsNotSent() {
        let cutoff = AutoSendCutoff(enabledAt: switchedOn)
        #expect(!cutoff.allowsAutomaticSend(creationDate: nil))
    }
}
