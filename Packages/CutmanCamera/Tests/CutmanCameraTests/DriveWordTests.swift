import Testing

@testable import CutmanCamera

struct DriveWordTests {
    struct Row: Sendable, CustomTestStringConvertible {
        var testDescription: String
        var isClosing = false
        var isInUse = false
        var ends: [DriveWord.End]
        var word: DriveWord?
    }

    static let table: [Row] = [
        Row(testDescription: "nothing happened", ends: []),
        Row(testDescription: "closed with its take", ends: [.init(isLate: false)]),
        Row(testDescription: "closing", isClosing: true, ends: [], word: .doNotUnplug),
        Row(testDescription: "closing, another is free", isClosing: true, ends: [.init(isLate: true)], word: .doNotUnplug),
        Row(testDescription: "closing, another is written", isClosing: true, isInUse: true, ends: [], word: .doNotUnplug),
        Row(testDescription: "closed late", ends: [.init(isLate: true)], word: .savedAndFree),
        Row(testDescription: "closed late, another is written", isInUse: true, ends: [.init(isLate: true)]),
        Row(testDescription: "two, both whole", ends: [.init(isLate: true), .init(isLate: false)], word: .savedAndFree),
        Row(testDescription: "stopped before the end", ends: [.init(.failed, isLate: true)], word: .free),
        Row(testDescription: "full", ends: [.init(.full, isLate: true)], word: .free),
        Row(testDescription: "too slow", ends: [.init(.tooSlow, isLate: true)], word: .free),
        Row(testDescription: "one whole, the next stopped", ends: [.init(isLate: true), .init(.full, isLate: false)], word: .free),
        Row(testDescription: "pulled out", ends: [.init(.disconnected, isLate: true)]),
        Row(testDescription: "whole, then pulled out", ends: [.init(isLate: true), .init(.disconnected, isLate: true)]),
        Row(
            testDescription: "pulled out, back, whole", ends: [.init(.disconnected, isLate: true), .init(isLate: true)],
            word: .savedAndFree),
    ]

    @Test(arguments: table) func whatIsSaid(_ row: Row) {
        #expect(DriveWord.now(isClosing: row.isClosing, isInUse: row.isInUse, ends: row.ends) == row.word)
    }
}
