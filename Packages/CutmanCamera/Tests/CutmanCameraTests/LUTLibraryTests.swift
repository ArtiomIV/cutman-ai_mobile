import Foundation
import Testing

@testable import CutmanCamera

struct LUTLibraryTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("lut-\(UUID().uuidString)")
    private let table = CubeLUT(size: 5) { $0 * SIMD3(0.9, 1, 0.7) }

    private func file(_ name: String, _ data: Data) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("src-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    @Test func startsWithTheFour() throws {
        let library = try LUTLibrary(root: root)
        #expect(library.all.map(\.name) == ["Contrasto", "Caldo", "Freddo", "Bianco e nero"])
        #expect(library.all.allSatisfy { !$0.isEditable && library.table($0.id) != nil })
        let id = BuiltInLUT.warm.rawValue
        #expect(throws: LUTError.builtIn) { try library.rename(id, to: "x") }
        #expect(throws: LUTError.builtIn) { try library.delete(id) }
        #expect(throws: LUTError.builtIn) { try library.duplicate(id) }
    }

    @Test func aLifeOnTheDisk() throws {
        let library = try LUTLibrary(root: root)
        let url = try file("arena_33.cube", table.cubeFile(title: "whatever"))
        let read = try LUTLibrary.read(url)
        #expect(read == table)
        #expect(library.all.count == 4, "reading keeps nothing")
        let first = try library.add(
            read, named: library.freeName(from: url.lastPathComponent), origin: .imported, at: Date(timeIntervalSince1970: 1))
        #expect(first.name == "arena_33")
        #expect(!first.id.contains("arena"), "an internal name on disk")
        let mine = try library.add(
            table, named: library.nextCreatedName, origin: .created, at: Date(timeIntervalSince1970: 2))
        #expect(mine.name == "Il mio 1" && library.nextCreatedName == "Il mio 2")
        try library.rename(first.id, to: "  Arena  ")
        let copy = try library.duplicate(mine.id, at: Date(timeIntervalSince1970: 3))
        #expect(copy.name == "Il mio 1 2" && copy.origin == .created)

        let again = try LUTLibrary(root: root)
        #expect(again.all == library.all)
        #expect(again.all.suffix(3).map(\.name) == ["Arena", "Il mio 1", "Il mio 1 2"])
        #expect(again.table(first.id) == table, "bit for bit")
        try again.delete(first.id)
        #expect(again.table(first.id) == nil && again.item(first.id) == nil)
        #expect(throws: LUTError.notFound) { try again.delete(first.id) }
        #expect(try LUTLibrary(root: root).all.count == 6)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 4)
    }

    @Test(arguments: [
        ("", LUTError.emptyName), (" \n ", .emptyName), ("caldo", .nameTaken), ("NESSUNO", .nameTaken),
        ("arena", .nameTaken), (String(repeating: "x", count: 41), .nameTooLong),
    ])
    func refusedNames(_ name: String, _ error: LUTError) throws {
        let library = try LUTLibrary(root: root)
        try library.add(table, named: "Arena", origin: .imported)
        let other = try library.add(table, named: "Altro", origin: .imported)
        #expect(throws: error) { try library.add(table, named: name, origin: .created) }
        #expect(throws: error) { try library.rename(other.id, to: name) }
        #expect(library.all.count == 6)
    }

    @Test func proposedNames() throws {
        let library = try LUTLibrary(root: root)
        let own = try library.add(table, named: "Arena", origin: .imported)
        try library.rename(own.id, to: "ARENA")
        #expect(library.freeName(from: "arena.cube") == "arena 2")
        #expect(library.freeName(from: ".cube") == ".cube")
        #expect(library.freeName(from: "a\nb.cube") == "a b")
        let long = library.freeName(from: String(repeating: "y", count: 90) + ".cube")
        #expect(long.count == 40)
        let kept = try library.add(table, named: long, origin: .imported)
        #expect(try library.duplicate(kept.id).name.count == 40)
    }

    @Test func refusedFiles() throws {
        func refusal(_ data: Data) throws -> LUTError? {
            let url = try file("x.cube", data)
            do throws(LUTError) {
                _ = try LUTLibrary.read(url)
                return nil
            } catch { return error }
        }
        #expect(try refusal(Data("LUT_3D_SIZE 2\n0 0 0".utf8)) == .damaged(.wrongCount(expected: 8, found: 1)))
        #expect(try refusal(Data("LUT_1D_SIZE 2\n".utf8)) == .oneDimensional)
        #expect(try refusal(Data("LUT_3D_SIZE 129\n".utf8)) == .tooManyPoints(129))
        #expect(try refusal(Data("LUT_3D_SIZE 1\n".utf8)) == .damaged(.unsupportedSize(1)))
        #expect(try refusal(Data([0, 1, 2])) == .damaged(.notText))
        #expect(throws: LUTError.unreadable) { try LUTLibrary.read(root.appendingPathComponent("none.cube")) }
        #expect(throws: LUTError.unreadable) { try LUTLibrary.read(FileManager.default.temporaryDirectory) }
        // A file with a hole: huge, and never read.
        let huge = try file("huge.cube", Data())
        let handle = try FileHandle(forWritingTo: huge)
        try handle.truncate(atOffset: 50_000_000_000)
        try handle.close()
        #expect(throws: LUTError.tooLarge) { try LUTLibrary.read(huge) }
        try FileManager.default.removeItem(at: huge)
    }

    @Test func everyRefusalIsExplained() {
        let all: [LUTError] = [
            .unreadable, .damaged(.wrongCount(expected: 8, found: 1)), .damaged(.badLine(3)), .damaged(.notText),
            .oneDimensional, .tooLarge, .tooManyPoints(129), .emptyName, .nameTooLong, .nameTaken, .builtIn, .notCreatedHere, .notFound, .damagedFile,
            .diskFull, .cannotWrite,
        ]
        #expect(Set(all.map { $0.explanation(for: "a.cube") }).count == all.count)
        #expect(
            all[1].explanation(for: "arena_33.cube")
                == "«arena_33.cube» è incompleto: mancano dei colori. Esportalo di nuovo dal programma con cui l'hai creato."
        )
    }

    @Test func oneDamagedLeavesTheOthers() throws {
        let library = try LUTLibrary(root: root)
        let ids = try (0..<4).map {
            try library.add(table, named: "L\($0)", origin: .imported, at: Date(timeIntervalSince1970: Double($0))).id
        }
        // Cut short; a value that is not a colour; no card; a card of nonsense.
        let cut = root.appendingPathComponent("\(ids[0]).lut")
        try Data(contentsOf: cut).dropLast(4).write(to: cut)
        let bad = root.appendingPathComponent("\(ids[1]).lut")
        var bytes = try Data(contentsOf: bad)
        bytes.replaceSubrange(100..<104, with: [0xFF, 0xFF, 0xFF, 0x7F])
        try bytes.write(to: bad)
        try FileManager.default.removeItem(at: root.appendingPathComponent("\(ids[2]).json"))
        try Data("7".utf8).write(to: root.appendingPathComponent("\(ids[3]).json"))

        let again = try LUTLibrary(root: root)
        // In the list, and said: not vanished.
        #expect(again.all.count == 8 && again.item(ids[0])?.isDamaged == true)
        #expect(again.item(ids[1])?.isDamaged == false, "only its colours are wrong: seen when they are read")
        for (id, name) in zip(ids, ["L0", "L1"]) {
            #expect(again.table(id) == nil && again.item(id)?.isDamaged == true && again.item(id)?.name == name)
            #expect(again.item(id)?.originText == "File rovinato: eliminalo o importalo di nuovo")
            #expect(throws: LUTError.damagedFile) { try again.duplicate(id) }
        }
        for id in ids.suffix(2) {
            #expect(again.table(id) == table)
            #expect(again.item(id)?.name == "LUT senza nome")
        }
        #expect(FileManager.default.fileExists(atPath: cut.path), "never deleted by itself")
        try again.rename(ids[0], to: "Rovinato")
        #expect(again.item(ids[0])?.isDamaged == true, "a new name does not repair it")
        try again.delete(ids[0])
        #expect(!FileManager.default.fileExists(atPath: cut.path) && again.all.count == 7)
    }

    /// iOS may not give the file for a while: the LUT stays in the list.
    @Test func aFailedReadLosesNothing() throws {
        let library = try LUTLibrary(root: root)
        let item = try library.add(table, named: "Arena", origin: .imported)
        let url = root.appendingPathComponent("\(item.id).lut")
        let good = try Data(contentsOf: url)
        let again = try LUTLibrary(root: root)
        try Data(repeating: 7, count: 99).write(to: url)
        #expect(again.table(item.id) == nil)
        #expect(again.item(item.id)?.name == "Arena" && again.item(item.id)?.isDamaged == true)
        try again.rename(item.id, to: "Ring")
        try good.write(to: url)
        #expect(again.table(item.id) == table && again.item(item.id)?.name == "Ring")
        #expect(again.item(item.id)?.isDamaged == false, "whole again")
        let third = try LUTLibrary(root: root)
        try FileManager.default.removeItem(at: url)
        #expect(third.table(item.id) == nil && third.item(item.id) == nil, "gone for good")
    }

    /// A library on disk with `count` LUTs, opened again: nothing in memory.
    private func reopened(
        _ count: Int, size: Int = 5, read: @escaping @Sendable (URL) throws -> Data
    ) throws -> (library: LUTLibrary, ids: [String]) {
        let first = try LUTLibrary(root: root)
        let ids = try (0..<count).map {
            try first.add(CubeLUT(size: size) { $0 }, named: "L\($0)", origin: .imported).id
        }
        return (try LUTLibrary(root: root, write: { try $0.write(to: $1) }, read: read), ids)
    }

    @Test func fewTablesInMemory() throws {
        let reads = Counter()
        let (library, ids) = try reopened(7, size: 33) {
            reads.add($0.deletingPathExtension().lastPathComponent)
            return try Data(contentsOf: $0)
        }
        for id in ids { #expect(library.table(id) != nil) }
        #expect(library.tablesInMemory == 4 && reads.all == ids)
        #expect(library.table(ids[6]) != nil && library.table(ids[3]) != nil && reads.all.count == 7, "at hand")
        // The strip asks for all of them: the one in use stays at hand.
        for id in ids { #expect(library.smallTable(id)?.size == 17) }
        #expect(library.tablesInMemory == 4 && reads.all.count == 10, "three of them had to be read")
        #expect(library.table(ids[3]) != nil && reads.all.count == 10)
        for id in ids { _ = library.smallTable(id) }
        #expect(reads.all.count == 10, "once each")
        try library.delete(ids[6])
        #expect(library.table(ids[6]) == nil && library.smallTable(ids[6]) == nil)
    }

    @Test func aSmallTableLooksTheSame() throws {
        let library = try LUTLibrary(root: root)
        for lut in BuiltInLUT.allCases {
            let small = try #require(library.smallTable(lut.rawValue))
            for step in 0...50 {
                let color = SIMD3(Float(step) / 50, 0.4, 1 - Float(step) / 50)
                #expect(abs(small.color(for: color) - lut.table.color(for: color)).max() < 0.01)
            }
        }
    }

    /// A slow disk stops nobody else.
    @Test func theListDoesNotWaitForTheDisk() throws {
        let (reading, go) = (DispatchSemaphore(value: 0), DispatchSemaphore(value: 0))
        let (library, ids) = try reopened(1) {
            reading.signal()
            #expect(go.wait(timeout: .now() + 3) == .success, "the list waited for the disk")
            return try Data(contentsOf: $0)
        }
        let id = ids[0]
        Thread { _ = library.table(id) }.start()
        reading.wait()
        #expect(library.all.count == 5)
        go.signal()
    }

    /// On threads of their own: they really run at the same time.
    private func together(_ count: Int, _ work: @escaping @Sendable (Int) -> Void) {
        let group = DispatchGroup()
        for index in 0..<count {
            group.enter()
            Thread {
                work(index)
                group.leave()
            }.start()
        }
        group.wait()
    }

    /// Two taps, two screens: never two LUTs with the same name.
    @Test func oneWriterAtATime() throws {
        let library = try LUTLibrary(root: root) { data, url in
            Thread.sleep(forTimeInterval: 0.1)
            try data.write(to: url)
        }
        let table = table
        together(4) { _ in _ = try? library.add(table, named: "Arena", origin: .created) }
        #expect(library.all.filter { $0.name == "Arena" }.count == 1)
        let ids = try (0..<4).map { try library.add(table, named: "L\($0)", origin: .created).id }
        together(4) { _ = try? library.rename(ids[$0], to: "Ring") }
        #expect(library.all.filter { $0.name == "Ring" }.count == 1)
        together(4) { _ in _ = try? library.duplicate(ids[0]) }
        #expect(Set(library.all.map(\.name)).count == library.all.count)
    }

    @Test(arguments: [
        (CocoaError(.fileWriteOutOfSpace) as any Error, LUTError.diskFull),
        (POSIXError(.ENOSPC), .diskFull), (CocoaError(.fileWriteNoPermission), .cannotWrite),
    ])
    func aFailedWriteLeavesNothing(_ error: any Error, _ reason: LUTError) throws {
        let library = try LUTLibrary(root: root) { data, url in
            // The small card fits, the table does not.
            if url.pathExtension == "lut" { throw error }
            try data.write(to: url)
        }
        #expect(throws: reason) { try library.add(table, named: "x", origin: .created) }
        #expect(library.all.count == 4)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @Test func exportsOnlyWhatWasMadeHere() throws {
        let library = try LUTLibrary(root: root)
        let mine = try library.add(table, named: "Ring/../\"blu\"", origin: .created)
        let folder = try file("x", Data()).deletingLastPathComponent()
        let url = try library.export(mine.id, to: folder)
        #expect(url.lastPathComponent == "Ring-..--blu-.cube")
        #expect(url.deletingLastPathComponent().lastPathComponent == folder.lastPathComponent)
        #expect(try LUTLibrary.read(url) == table)
        let other = try library.add(table, named: "y", origin: .imported)
        #expect(throws: LUTError.notCreatedHere) { try library.export(other.id, to: folder) }
    }
}

/// Names, in the order they came.
final class Counter: @unchecked Sendable {
    // @unchecked: `names` is touched only under `lock`.
    private let lock = NSLock()
    private var names: [String] = []
    var all: [String] { lock.withLock { names } }
    func add(_ name: String) { lock.withLock { names.append(name) } }
}

@MainActor
struct ControllerLUTTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctl-\(UUID().uuidString)")
    private let outside = Outside()
    private let driver = FakeDriver(.twoLenses)
    private let table = CubeLUT(size: 5) { $0 * SIMD3(0.9, 1, 0.7) }

    private func opened() async throws -> CameraController {
        let library = try LUTLibrary(root: root.appendingPathComponent("luts"))
        let camera = CameraController(
            driver: driver, store: try RecordingStore(root: root.appendingPathComponent("rec")),
            environment: outside.environment(library: library))
        await camera.open(camera: true, microphone: true)
        return camera
    }

    @Test func savedAndInUse() async throws {
        let camera = try await opened()
        let item = try await camera.saveLUT(table, named: "Il mio 1", origin: .created)
        #expect(camera.luts.last == item && camera.book.current.lutID == item.id)
        #expect(driver.hasLUT && !camera.isLUTMissing)
        #expect(camera.lutName(item.id) == "Il mio 1" && camera.lutName(nil) == "Nessuno")
        await #expect(throws: LUTError.nameTaken) {
            try await camera.saveLUT(table, named: "il MIO 1", origin: .created)
        }
        #expect(camera.book.current.lutID == item.id, "a refusal changes nothing")
        try await camera.renameLUT(item.id, to: "Ring")
        #expect(camera.lutName(item.id) == "Ring")
    }

    /// The first reading of a file is never the main thread's.
    @Test func theDiskIsForOtherThreads() async throws {
        let folder = root.appendingPathComponent("luts")
        let id = try LUTLibrary(root: folder).add(table, named: "Arena", origin: .imported).id
        let threads = Counter()
        let library = try LUTLibrary(root: folder, write: { try $0.write(to: $1) }) {
            threads.add(Thread.isMainThread ? "main" : "other")
            return try Data(contentsOf: $0)
        }
        let camera = CameraController(
            driver: driver, store: try RecordingStore(root: root.appendingPathComponent("rec")),
            environment: outside.environment(library: library))
        await camera.open(camera: true, microphone: true)
        await camera.change { $0.lutID = id }
        #expect(driver.hasLUT && threads.all == ["other"])
        try Data(repeating: 7, count: 50).write(to: folder.appendingPathComponent("\(id).lut"))
        let again = try LUTLibrary(root: folder, write: { try $0.write(to: $1) }) {
            threads.add(Thread.isMainThread ? "main" : "other")
            return try Data(contentsOf: $0)
        }
        let second = CameraController(
            driver: driver, store: try RecordingStore(root: root.appendingPathComponent("rec")),
            environment: outside.environment(library: again))
        await second.open(camera: true, microphone: true)
        #expect(second.book.current.lutID == id && second.isLUTMissing && !driver.hasLUT)
        #expect(second.lutName(id) == "Arena", "not «LUT eliminato»")
        second.preview(LUTRecipe(), from: id)
        await second.cooking?.value
        #expect(!threads.all.contains("main"))
    }

    /// Whole when the app started, damaged when it is chosen: the list says it.
    @Test func damagedWhileInTheList() async throws {
        let camera = try await opened()
        let item = try await camera.saveLUT(table, named: "Arena", origin: .created, use: false)
        let camera2 = try await opened()
        try Data(repeating: 7, count: 50).write(to: root.appendingPathComponent("luts/\(item.id).lut"))
        #expect(camera2.luts.last?.isDamaged == false)
        await camera2.change { $0.lutID = item.id }
        #expect(camera2.isLUTMissing && camera2.luts.last?.isDamaged == true && camera2.luts.last?.canExport == false)
    }

    @Test func deletingTheOneInUse() async throws {
        let camera = try await opened()
        let item = try await camera.saveLUT(table, named: "Il mio 1", origin: .created)
        try await camera.use { try $0.create(named: "Ring") }
        #expect(camera.presets(usingLUT: item.id).map(\.name) == ["Ring"])
        await camera.record(rotation: 90)
        #expect(try await camera.deleteLUT(item.id) == LUTDeletion(name: "Il mio 1", wasInUse: true))
        #expect(camera.state == .recording, "the recording goes on")
        #expect(camera.book.current.lutID == nil && !driver.hasLUT && !camera.isLUTMissing)
        #expect(camera.lutName(camera.book.active?.settings.lutID) == "LUT eliminato")
        let copy = try await camera.duplicateLUTOfAnother(table)
        #expect(try await camera.deleteLUT(copy).wasInUse == false)
        await camera.stop()
    }
}

extension CameraController {
    fileprivate func duplicateLUTOfAnother(_ table: CubeLUT) async throws -> String {
        let item = try await saveLUT(table, named: "Altro", origin: .imported, use: false)
        return try await duplicateLUT(item.id).id
    }
}
