import Foundation
import Testing

@testable import CutmanCamera

struct CameraJournalTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("journal-\(UUID().uuidString)")

    private func made() throws -> CameraJournal {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return CameraJournal(folder: folder)
    }

    private func lines(_ journal: CameraJournal) async -> [String] {
        await journal.text().split(separator: "\n").map(String.init)
    }

    @Test func theLastOnesAfterARestart() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try made()
        for number in 1...290 { first.add("line \(number)") }
        #expect(await lines(first).count == 290)
        let second = try made()
        #expect(await lines(second).last?.hasSuffix(" line 290") == true)
        for number in 291...320 { second.add("line \(number)", "12 ms") }
        let kept = await lines(second)
        #expect(kept.count == 300 && kept.first?.hasSuffix(" line 21") == true)
        #expect(kept.last?.hasSuffix(" line 320, 12 ms") == true)
        #expect(await lines(try made()) == kept)
    }

    @Test func theSameLinesAreCounted() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let journal = try made()
        journal.add("before")
        journal.hush()
        for number in 1...50 {
            journal.add("start", "\(number) ms")
            journal.add("failed")
        }
        journal.add("another")
        journal.speak()
        journal.add("start")
        let words = await lines(journal).map { $0.split(separator: " ", maxSplits: 1).last.map(String.init) ?? "" }
        #expect(
            words == ["before", "start, 1 ms", "failed", "another", "the same lines again, 98 left out", "start"])
    }

    @Test func theReport() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let journal = try made()
        let empty = await TroubleReport.text(header: ["CutManAI 1"], folder: folder, journal: journal)
        #expect(empty.hasPrefix("CutManAI 1\n") && empty.contains("nessuno") && empty.contains("vuoto"))
        journal.add("open")
        let error = ErrorCause(domain: "NSCocoaErrorDomain", code: 642, text: "SSD di Mario")
        CameraFailureLog(folder: folder).add(CameraFailure(stage: .configure, causes: [error], isInFront: true))
        DriveFailureLog(folder: folder).add(DriveFailure(work: .take, stage: .create, causes: [error], fps: 60))
        let text = await TroubleReport.text(header: [], folder: folder, journal: journal)
        #expect(text.components(separatedBy: "642").count == 3 && text.contains(" open"))
        #expect(!text.contains("Mario"))
    }
}
