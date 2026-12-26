import CutmanTransfer
import Foundation
import Testing

@testable import CutmanAppModel

@Suite("Which video is on its way, and how far")
struct RegiaSendingTests {
    @Test("the one that travels among those sent with it")
    func number() async throws {
        let seeds = try Seeds()
        // Delivered before the others came: another moment of the evening.
        _ = try await seeds.delivered("OLD.MOV")
        let first = try await seeds.sending("ONE.MOV", confirmed: 1)
        _ = try await seeds.queued("THREE.MOV")
        _ = try await seeds.toPrepare("FOUR.MOV")
        var sending = try #require(RegiaSending(try await seeds.store.items()))
        #expect(sending.number == 1 && sending.total == 3)
        #expect(sending.progress == Double(Seeds.partSize) / 1_800_000_000)
        #expect(sending.headline == "Invio alla regia" && sending.detail == "Video 1 di 3 · 3 %")

        _ = try await seeds.store.update(first.id, event: .delivered)
        #expect(RegiaSending(try await seeds.store.items()) == nil, "nothing travels between two videos")
        _ = try await seeds.sending("TWO.MOV", confirmed: 17)
        sending = try #require(RegiaSending(try await seeds.store.items()))
        #expect(sending.number == 2 && sending.total == 4, "the one that arrived meanwhile counts, the old one does not")
        #expect(sending.detail == "Video 2 di 4 · 63 %")
    }

    @Test("alone it has no number; one being checked is over for the phone")
    func alone() async throws {
        let seeds = try Seeds()
        _ = try await seeds.sending(confirmed: 0)
        #expect(try #require(RegiaSending(try await seeds.store.items())).detail == "1 video in invio · 0 %")
        _ = try await seeds.verifying()
        #expect(try #require(RegiaSending(try await seeds.store.items())).detail == "Video 2 di 2 · 0 %")
    }

    @Test("what does not go in this evening does not count")
    func others() async throws {
        let seeds = try Seeds()
        _ = try await seeds.stopped(.eventChanged, eventID: "evening-0")
        _ = try await seeds.stopped(.fileTooLarge)
        _ = try await seeds.delivered("OLD.MOV")
        #expect(RegiaSending(try await seeds.store.items()) == nil)
        _ = try await seeds.sending(confirmed: 1)
        #expect(try #require(RegiaSending(try await seeds.store.items())).total == 1)
        _ = try await seeds.stopped(.regiaUnreachable)
        #expect(try #require(RegiaSending(try await seeds.store.items())).total == 2, "it goes on by itself")
    }

    @Test("nothing to send, being prepared, being checked: nothing travels")
    func none() async throws {
        let seeds = try Seeds()
        #expect(RegiaSending([]) == nil)
        _ = try await seeds.preparing()
        _ = try await seeds.verifying()
        #expect(RegiaSending(try await seeds.store.items()) == nil)
    }
}
