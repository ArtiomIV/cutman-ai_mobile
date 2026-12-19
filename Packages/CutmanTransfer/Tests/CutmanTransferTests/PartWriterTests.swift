import CryptoKit
import Foundation
import Testing

@testable import CutmanTransfer

@Suite("PartWriter: parts and SHA-256 in one pass")
struct PartWriterTests {
    let folder = TemporaryFolder()

    private func write(_ data: Data, partSize: Int64, chunkSize: Int) async throws -> (PreparedFile, URL) {
        let directory = folder.url.appendingPathComponent("item", isDirectory: true)
        let writer = try PartWriter(directory: directory, partSize: partSize)
        try await MemoryChunkSource(data: data, chunkSize: chunkSize).read { try writer.append($0) }
        return (try writer.finish(), directory)
    }

    /// Checks everything against an independent computation over `data`.
    private func verify(_ file: PreparedFile, directory: URL, source data: Data, partSize: Int64) throws {
        let plan = try PartPlan(fileSize: Int64(data.count), partSize: partSize)
        #expect(file.size == Int64(data.count))
        #expect(file.partSize == partSize)
        #expect(file.sha256 == sha256Hex(data))
        #expect(file.parts.count == plan.partCount)
        #expect(file.plan == plan)
        for (index, range) in plan.ranges.enumerated() {
            let expected = data.subdata(in: Int(range.lowerBound)..<Int(range.upperBound))
            let onDisk = try Data(contentsOf: directory.appendingPathComponent(StagingArea.partFileName(index)))
            #expect(onDisk == expected, "part \(index) differs from the source range")
            #expect(file.parts[index].index == index)
            #expect(file.parts[index].length == Int64(expected.count))
            #expect(file.parts[index].sha256 == sha256Hex(expected))
        }
        // The journal stays until the queue saved the item (`forgetJournal`).
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
            .filter { $0 != PartWriter.journalName }
        #expect(names == (0..<plan.partCount).map(StagingArea.partFileName))
    }

    @Test("exact multiple of the part size: equal parts")
    func exactMultiple() async throws {
        let data = testBytes(count: 4 * 1000)
        let (file, directory) = try await write(data, partSize: 1000, chunkSize: 333)
        try verify(file, directory: directory, source: data, partSize: 1000)
        #expect(file.parts.map(\.length) == [1000, 1000, 1000, 1000])
    }

    @Test("remainder: the last part is short")
    func remainder() async throws {
        let data = testBytes(count: 3 * 1000 + 17)
        let (file, directory) = try await write(data, partSize: 1000, chunkSize: 256)
        try verify(file, directory: directory, source: data, partSize: 1000)
        #expect(file.parts.last?.length == 17)
    }

    @Test("a file smaller than one part travels as one short part")
    func tinyFile() async throws {
        let data = testBytes(count: 5)
        let (file, directory) = try await write(data, partSize: 8 * mib, chunkSize: 4096)
        try verify(file, directory: directory, source: data, partSize: 8 * mib)
        #expect(file.parts.count == 1)
    }

    @Test("one byte")
    func oneByte() async throws {
        let data = Data([0x2A])
        let (file, directory) = try await write(data, partSize: 1000, chunkSize: 1)
        try verify(file, directory: directory, source: data, partSize: 1000)
    }

    @Test(
        "any chunk size gives the same parts (chunks across part borders, bigger than a part)",
        arguments: [1, 7, 999, 1000, 1001, 2500, 100_000])
    func chunkSizesDoNotMatter(chunkSize: Int) async throws {
        let data = testBytes(count: 5 * 1000 + 3, seed: UInt64(chunkSize))
        let (file, directory) = try await write(data, partSize: 1000, chunkSize: chunkSize)
        try verify(file, directory: directory, source: data, partSize: 1000)
    }

    @Test("real part size: a 20 MiB file in 8 MiB parts")
    func realSizes() async throws {
        let data = testBytes(count: Int(20 * mib) + 123)
        let (file, directory) = try await write(data, partSize: 8 * mib, chunkSize: 1_048_576 + 7)
        try verify(file, directory: directory, source: data, partSize: 8 * mib)
        #expect(file.parts.count == 3)
    }

    @Test("an empty source is refused and leaves nothing on disk")
    func emptySource() throws {
        let directory = folder.url.appendingPathComponent("empty", isDirectory: true)
        let writer = try PartWriter(directory: directory, partSize: 1000)
        #expect(throws: PreparationError.emptySource) { try writer.finish() }
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test("discard deletes every part written so far; the writer is closed")
    func discard() throws {
        let directory = folder.url.appendingPathComponent("discard", isDirectory: true)
        let writer = try PartWriter(directory: directory, partSize: 1000)
        try writer.append(testBytes(count: 2500))
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("part-00001").path))
        writer.discard()
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        #expect(throws: PreparationError.writerClosed) { try writer.append(Data([1])) }
        #expect(throws: PreparationError.writerClosed) { try writer.finish() }
    }

    @Test("a new preparation starts clean: leftovers of a cut one are removed")
    func startsClean() async throws {
        let directory = folder.url.appendingPathComponent("item", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("stale".utf8).write(to: directory.appendingPathComponent("part-00007"))
        let data = testBytes(count: 1500)
        let (file, _) = try await write(data, partSize: 1000, chunkSize: 100)
        try verify(file, directory: directory, source: data, partSize: 1000)
    }

    @Test("finish twice is refused")
    func finishTwice() throws {
        let writer = try PartWriter(directory: folder.url.appendingPathComponent("twice"), partSize: 10)
        try writer.append(Data([1, 2, 3]))
        _ = try writer.finish()
        #expect(throws: PreparationError.writerClosed) { try writer.finish() }
    }

    @Test("a source error stops the read; the error is the source's")
    func sourceError() async throws {
        let directory = folder.url.appendingPathComponent("broken", isDirectory: true)
        let writer = try PartWriter(directory: directory, partSize: 1000)
        let source = MemoryChunkSource(data: testBytes(count: 5000), chunkSize: 1000, failAfter: (2000, .notOnDevice))
        await #expect(throws: ChunkSourceError.notOnDevice) {
            try await source.read { try writer.append($0) }
        }
        #expect(writer.bytesWritten == 2000)
    }

    @Test("the file source reads a file in order")
    func fileSource() async throws {
        let data = testBytes(count: 12_345)
        let url = folder.url.appendingPathComponent("source.bin")
        try data.write(to: url)
        let (file, directory) = try await {
            let directory = folder.url.appendingPathComponent("from-file", isDirectory: true)
            let writer = try PartWriter(directory: directory, partSize: 4096)
            try await FileChunkSource(url: url, chunkSize: 1000).read { try writer.append($0) }
            return (try writer.finish(), directory)
        }()
        try verify(file, directory: directory, source: data, partSize: 4096)
        await #expect(throws: ChunkSourceError.unreadable) {
            try await FileChunkSource(url: folder.url.appendingPathComponent("missing")).read { _ in }
        }
    }

    @Test("a full disk becomes notEnoughSpace, other write errors writeFailed")
    func errorMapping() {
        #expect(PartWriter.map(CocoaError(.fileWriteOutOfSpace)) == .notEnoughSpace(needed: nil, available: nil))
        #expect(PartWriter.map(POSIXError(.ENOSPC)) == .notEnoughSpace(needed: nil, available: nil))
        let wrapped = NSError(
            domain: NSCocoaErrorDomain, code: 512, userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOSPC) as NSError])
        #expect(PartWriter.map(wrapped) == .notEnoughSpace(needed: nil, available: nil))
        #expect(PartWriter.map(CocoaError(.fileWriteNoPermission)) == .writeFailed)
    }
}

@Suite("Space check before preparing")
struct SpaceCheckTests {
    let url = URL(fileURLWithPath: "/tmp")
    let gib: Int64 = 1024 * 1024 * 1024

    @Test("file size plus 1 GiB is enough, one byte less is not")
    func boundary() throws {
        let size: Int64 = 3 * gib
        try SpaceCheck.check(fileSize: size, at: url, probe: FixedFreeSpace(bytes: size + gib))
        #expect(throws: PreparationError.notEnoughSpace(needed: size + gib, available: size + gib - 1)) {
            try SpaceCheck.check(fileSize: size, at: url, probe: FixedFreeSpace(bytes: size + gib - 1))
        }
    }

    @Test("the bytes already written count: only the rest plus 1 GiB is needed")
    func alreadyOnDisk() throws {
        let size: Int64 = 3 * gib
        try SpaceCheck.check(fileSize: size, alreadyOnDisk: gib, at: url, probe: FixedFreeSpace(bytes: 3 * gib))
        #expect(throws: PreparationError.notEnoughSpace(needed: 3 * gib, available: 3 * gib - 1)) {
            try SpaceCheck.check(fileSize: size, alreadyOnDisk: gib, at: url, probe: FixedFreeSpace(bytes: 3 * gib - 1))
        }
        // More on disk than the file (a stale leftover): never a negative need.
        try SpaceCheck.check(fileSize: size, alreadyOnDisk: 9 * gib, at: url, probe: FixedFreeSpace(bytes: gib))
    }

    @Test("an unknown size checks the margin only")
    func unknownSize() throws {
        try SpaceCheck.check(fileSize: nil, at: url, probe: FixedFreeSpace(bytes: gib))
        #expect(throws: PreparationError.notEnoughSpace(needed: nil, available: gib - 1)) {
            try SpaceCheck.check(fileSize: nil, at: url, probe: FixedFreeSpace(bytes: gib - 1))
        }
    }

    @Test("when the system does not report the free space, nothing is prepared")
    func unknownFreeSpace() {
        #expect(throws: PreparationError.notEnoughSpace(needed: 10 + gib, available: nil)) {
            try SpaceCheck.check(fileSize: 10, at: url, probe: FixedFreeSpace(bytes: nil))
        }
    }

    @Test("the real probe reads a positive number for a folder that does not exist yet")
    func realProbe() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("no/such/folder")
        let bytes = VolumeFreeSpace().availableBytes(at: missing)
        #expect((bytes ?? 0) > 0)
    }
}
