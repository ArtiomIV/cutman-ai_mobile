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

    /// Values nobody uses: no asterisk, but they go away and come back with
    /// the others.
    @Test func theValuesOfACustomFormatNotInUse() throws {
        var book = PresetBook()
        try book.create(named: "Ring")
        book.current.custom.megabits = 120
        let before = book
        #expect(!book.isModified && book.differences(lutName: { _ in "" }).isEmpty)
        let restored = try #require(try book.restore(.preset))
        #expect(book.current.custom == CustomFormat())
        book.undo(restored)
        let selected = try #require(try book.select(before.presets[0].id))
        #expect(book.current.custom == CustomFormat())
        book.undo(selected)
        #expect(book == before)
        try book.saveToActive()
        #expect(book.active?.settings.custom.megabits == 120)
        book.current.saveFormat = .custom
        #expect(book.isModified && book.differences(lutName: { _ in "" }).map(\.setting) == [.saveFormat])
        book.current.custom.megabits = 80
        #expect(book.differences(lutName: { _ in "" }).map(\.setting) == [.saveFormat, .custom])
    }

    /// The values, the preset in use and its asterisk; the saved ones never.
    @Test(arguments: [PresetBook.Origin.preset, .app]) func restoringAndBack(origin: PresetBook.Origin) throws {
        var book = PresetBook()
        book.current.lutID = "mine"
        try book.create(named: "Ring")
        book.current.wantedFPS = 120
        book.current.whiteBalance = .fixed(WhiteBalance(kelvin: 4300, tint: 5))
        let before = book
        let undo = try #require(try book.restore(origin))
        #expect(book.current == (origin == .preset ? before.presets[0].settings : CameraSettings()))
        #expect(book.activeID == (origin == .preset ? before.activeID : nil))
        #expect(!book.isModified && book.presets == before.presets)
        book.undo(undo)
        #expect(book == before && book.isModified)
    }

    @Test func restoringWithoutAPreset() throws {
        var book = PresetBook()
        book.current.iso = .fixed(400)
        let before = book
        #expect(book.settings(of: .preset) == nil)
        #expect(throws: PresetError.notFound) { try book.restore(.preset) }
        #expect(book == before)
        let undo = try #require(try book.restore(.app))
        #expect(book == PresetBook())
        book.undo(undo)
        #expect(book == before)
    }

    @Test(arguments: [PresetBook.Origin.preset, .app]) func nothingToRestore(origin: PresetBook.Origin) throws {
        var book = PresetBook()
        try book.create(named: "Ring")
        let before = book
        #expect(try book.restore(origin) == nil)
        #expect(book == before, "the preset stays in use too")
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
        _ = try book.restore(.preset)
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
