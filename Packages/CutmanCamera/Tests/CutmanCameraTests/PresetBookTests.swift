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
