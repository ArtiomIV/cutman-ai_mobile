import Foundation
import Testing

@testable import CutmanCamera

struct PresetBookTests {
    @Test func aPresetChangesOnlyWithTheButton() throws {
        var book = PresetBook()
        try book.create(named: "Ring")
        #expect(!book.isModified)
        book.current.iso = .fixed(800)
        #expect(book.isModified)
        #expect(book.active?.settings.iso == .auto)
        try book.saveToActive()
        #expect(!book.isModified)
        #expect(book.active?.settings.iso == .fixed(800))
    }

    @Test func revert() throws {
        var book = PresetBook()
        try book.create(named: "Ring")
        book.current.wantedFPS = 120
        try book.revert()
        #expect(book.current.wantedFPS == 30)
        #expect(!book.isModified)
    }

    @Test func changingPresetCanBeUndone() throws {
        var book = PresetBook()
        let ring = try book.create(named: "Ring")
        book.current.wantedFPS = 60
        let fast = try book.create(named: "Fast")
        book.current.iso = .fixed(400)
        let undo = try #require(try book.select(ring.id))
        #expect(book.current.wantedFPS == 30)
        book.undo(undo)
        #expect(book.current.iso == .fixed(400))
        #expect(book.activeID == fast.id)
        #expect(book.isModified)
        try book.revert()
        let nothingLost = try book.select(ring.id)
        #expect(nothingLost == nil)
    }

    /// Never saved, or of a preset that is gone: nothing else keeps them.
    @Test(arguments: [true, false]) func valuesOfNoPresetComeBackToo(hadOne: Bool) throws {
        var saved = PresetBook()
        saved.current.iso = .fixed(1600)
        let ring = try saved.create(named: "Ring")
        if hadOne {
            try saved.delete(try saved.create(named: "Gone").id)
        } else {
            // As it is on disk: presets, none in use.
            var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
            json["activeID"] = nil
            saved = try JSONDecoder().decode(PresetBook.self, from: JSONSerialization.data(withJSONObject: json))
        }
        #expect(saved.activeID == nil)
        var book = saved
        #expect(try book.select(ring.id) == nil, "the same values: nothing is lost")
        book = saved
        book.current.iso = .fixed(400)
        let undo = try #require(try book.select(ring.id))
        #expect(book.current.iso == .fixed(1600) && book.activeID == ring.id)
        book.undo(undo)
        #expect(book.current.iso == .fixed(400) && book.activeID == nil)
    }

    @Test func names() throws {
        var book = PresetBook()
        let ring = try book.create(named: "  Ring ")
        #expect(ring.name == "Ring")
        #expect(throws: PresetError.nameTaken) { try book.create(named: "ring") }
        #expect(throws: PresetError.emptyName) { try book.create(named: "  ") }
        try book.rename(ring.id, to: "RING")
        #expect(try book.duplicate(ring.id).name == "RING 2")
        #expect(try book.duplicate(ring.id).name == "RING 3")
    }

    @Test func longNames() throws {
        var book = PresetBook()
        #expect(throws: PresetError.nameTooLong) { try book.create(named: String(repeating: "x", count: 41)) }
        let long = try book.create(named: String(repeating: "x", count: 40))
        #expect(try book.duplicate(long.id).name == String(repeating: "x", count: 38) + " 2")
    }

    @Test func proposesAFreeName() throws {
        var book = PresetBook()
        #expect(book.proposedName == "Preset 1")
        for name in ["Interno", "preset 4", "Interviste"] { try book.create(named: name) }
        #expect(book.proposedName == "Preset 5")
    }

    @Test func deletingKeepsTheSettingsInUse() throws {
        var book = PresetBook()
        book.current.lutID = "mine"
        let ring = try book.create(named: "Ring")
        #expect(book.presets(usingLUT: "mine").map(\.name) == ["Ring"])
        try book.delete(ring.id)
        #expect(book.current.lutID == "mine")
        #expect(book.activeID == nil)
        #expect(throws: PresetError.notFound) { try book.saveToActive() }
    }

    @Test func survivesTheDisk() throws {
        var book = PresetBook()
        book.current.whiteBalance = .fixed(WhiteBalance(kelvin: 4300, tint: 5))
        try book.create(named: "Ring")
        book.current.shutter = .fixed(0.01)
        let back = try JSONDecoder().decode(PresetBook.self, from: JSONEncoder().encode(book))
        #expect(back == book)
        #expect(back.isModified)
    }
}
