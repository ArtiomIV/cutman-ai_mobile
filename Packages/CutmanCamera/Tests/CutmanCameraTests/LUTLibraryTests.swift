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
            .oneDimensional, .tooLarge, .tooManyPoints(129), .emptyName, .nameTooLong, .nameTaken, .builtIn, .notCreatedHere, .notFound,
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
        #expect(again.item(ids[0]) == nil && again.table(ids[0]) == nil)
        #expect(again.table(ids[1]) == nil && again.item(ids[1]) == nil)
        for id in ids.suffix(2) {
            #expect(again.table(id) == table)
            #expect(again.item(id)?.name == "LUT senza nome")
        }
        #expect(FileManager.default.fileExists(atPath: cut.path), "never deleted by itself")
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
