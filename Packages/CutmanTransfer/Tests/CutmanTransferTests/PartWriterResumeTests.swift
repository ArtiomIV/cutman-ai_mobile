import Foundation
import Testing

@testable import CutmanTransfer

/// T16.13: a preparation cut short (iOS suspended or killed the app in the
/// background) goes on from the parts already written.
@Suite("PartWriter: a preparation cut short resumes from its full parts")
struct PartWriterResumeTests {
    let folder = TemporaryFolder()
    let partSize: Int64 = 1000

    private var directory: URL { folder.url.appendingPathComponent("item", isDirectory: true) }

    /// A writer that received the first `bytes` of `data` and was then
    /// abandoned (no finish, no discard: the process went away).
    private func cutShort(_ data: Data, after bytes: Int) async throws {
        let writer = try PartWriter(directory: directory, partSize: partSize)
        try await MemoryChunkSource(data: data.prefix(bytes), chunkSize: 300).read { try writer.append($0) }
    }

    private func finish(_ data: Data, resume: Bool = true) async throws -> (PreparedFile, Int64) {
        let writer = try PartWriter(directory: directory, partSize: partSize, resume: resume)
        try await MemoryChunkSource(data: data, chunkSize: 256).read { try writer.append($0) }
        let file = try writer.finish()
        return (file, writer.bytesResumed)
    }

    /// What a fresh writer makes of `data`, for comparison.
    private func fresh(_ data: Data) async throws -> PreparedFile {
        let other = folder.url.appendingPathComponent("fresh-\(UUID().uuidString)", isDirectory: true)
        let writer = try PartWriter(directory: other, partSize: partSize)
        try await MemoryChunkSource(data: data, chunkSize: 512).read { try writer.append($0) }
        return try writer.finish()
    }

    private func checkOnDisk(_ file: PreparedFile, source data: Data) throws {
        for part in file.parts {
            let start = part.index * Int(partSize)
            let expected = data.subdata(in: start..<(start + Int(part.length)))
            let onDisk = try Data(contentsOf: directory.appendingPathComponent(StagingArea.partFileName(part.index)))
            #expect(onDisk == expected, "part \(part.index)")
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
            .filter { $0 != PartWriter.journalName }
        #expect(names == file.parts.map { StagingArea.partFileName($0.index) }, "only the parts (and the journal)")
    }

    @Test("cut after 2.5 parts: the 2 full parts are checked, not written again; the result is a fresh one's")
    func resumes() async throws {
        let data = testBytes(count: 4 * 1000 + 17, seed: 1)
        try await cutShort(data, after: 2500)
        let before = try FileManager.default.attributesOfItem(
            atPath: directory.appendingPathComponent(StagingArea.partFileName(0)).path)[.modificationDate] as? Date
        let (file, resumed) = try await finish(data)
        #expect(resumed == 2000)
        #expect(file == (try await fresh(data)))
        try checkOnDisk(file, source: data)
        let after = try FileManager.default.attributesOfItem(
            atPath: directory.appendingPathComponent(StagingArea.partFileName(0)).path)[.modificationDate] as? Date
        #expect(before == after, "part 0 was not written again")
    }

    @Test("cut again and again (one more part each wake): every wake goes on from the last")
    func resumesAcrossWakes() async throws {
        let data = testBytes(count: 5 * 1000 + 3, seed: 2)
        try await cutShort(data, after: 1200)
        var resumedEach: [Int64] = []
        for cut in [2100, 3999, 4000] {
            let writer = try PartWriter(directory: directory, partSize: partSize, resume: true)
            try await MemoryChunkSource(data: data.prefix(cut), chunkSize: 300).read { try writer.append($0) }
            resumedEach.append(writer.bytesResumed)
        }
        #expect(resumedEach == [1000, 2000, 3000])
        let (file, resumed) = try await finish(data)
        #expect(resumed == 4000)
        #expect(file == (try await fresh(data)))
        try checkOnDisk(file, source: data)
    }

    @Test("the source changed in part 1: part 1 is written anew, the later kept parts dropped")
    func changedSource() async throws {
        let old = testBytes(count: 4 * 1000, seed: 3)
        try await cutShort(old, after: 3500)
        var new = old
        new[1500] ^= 0xFF
        let (file, resumed) = try await finish(new)
        #expect(resumed == 1000, "only part 0 was the same")
        #expect(file == (try await fresh(new)))
        try checkOnDisk(file, source: new)
    }

    @Test("the source is now shorter than the parts kept: nothing stale stays")
    func shorterSource() async throws {
        let old = testBytes(count: 4 * 1000, seed: 4)
        try await cutShort(old, after: 3000)
        let short = old.prefix(1500)
        let (file, _) = try await finish(Data(short))
        #expect(file == (try await fresh(Data(short))))
        try checkOnDisk(file, source: Data(short))
    }

    @Test("without resume, or with another part size, or a damaged journal: from the first byte")
    func notResumed() async throws {
        let data = testBytes(count: 3 * 1000, seed: 5)
        try await cutShort(data, after: 2000)
        #expect(try await finish(data, resume: false).1 == 0)

        try await cutShort(data, after: 2000)
        let other = try PartWriter(directory: directory, partSize: 500, resume: true)
        try await MemoryChunkSource(data: data, chunkSize: 256).read { try other.append($0) }
        #expect(other.bytesResumed == 0)
        _ = try other.finish()

        try await cutShort(data, after: 2000)
        try Data("{".utf8).write(to: directory.appendingPathComponent(PartWriter.journalName))
        #expect(try await finish(data).1 == 0)

        try await cutShort(data, after: 2000)
        try Data(count: 10).write(to: directory.appendingPathComponent(StagingArea.partFileName(1)))
        let (file, resumed) = try await finish(data)
        #expect(resumed == 1000, "a part file of the wrong length is not trusted, nor anything after it")
        try checkOnDisk(file, source: data)
    }

    private func journal() throws -> [String: Any] {
        let data = try Data(contentsOf: directory.appendingPathComponent(PartWriter.journalName))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("a kept part changed on disk (same length, record intact): compared with the source, written anew")
    func keptFileDamaged() async throws {
        let data = testBytes(count: 4 * 1000 + 17, seed: 6)
        try await cutShort(data, after: 2500)
        let url = directory.appendingPathComponent(StagingArea.partFileName(1))
        var damaged = try Data(contentsOf: url)
        damaged[700] ^= 0x55
        try damaged.write(to: url)
        let (file, resumed) = try await finish(data)
        #expect(resumed == 1000, "part 0 checked; part 1 differs from byte 700 and is written on from there")
        #expect(file == (try await fresh(data)))
        try checkOnDisk(file, source: data)
    }

    @Test("a stale record but a part file with the source's bytes: kept, the record corrected")
    func staleRecordKept() async throws {
        let data = testBytes(count: 3 * 1000 + 5, seed: 7)
        try await cutShort(data, after: 2200)
        var record = try journal()
        var parts = try #require(record["parts"] as? [[String: Any]])
        parts[0]["sha256"] = String(repeating: "0", count: 64)
        record["parts"] = parts
        try JSONSerialization.data(withJSONObject: record).write(
            to: directory.appendingPathComponent(PartWriter.journalName))
        let (file, resumed) = try await finish(data)
        #expect(resumed == 2000)
        #expect(file == (try await fresh(data)))
        try checkOnDisk(file, source: data)
    }

    @Test("finish keeps the journal: a crash before the item is saved keeps every full part; forgetJournal ends it")
    func journalOutlivesFinish() async throws {
        let data = testBytes(count: 3 * 1000 + 5, seed: 8)
        _ = try await finish(data, resume: false)
        #expect(FileManager.default.fileExists(
            atPath: directory.appendingPathComponent(PartWriter.journalName).path))
        // ...the process dies before the queue saved «pronto»: the relaunch prepares again.
        let (again, resumed) = try await finish(data)
        #expect(resumed == 3000, "the three full parts are not written again")
        try checkOnDisk(again, source: data)
        PartWriter.forgetJournal(in: directory)
        #expect(try await finish(data).1 == 0, "without the journal nothing is trusted")
    }
}
