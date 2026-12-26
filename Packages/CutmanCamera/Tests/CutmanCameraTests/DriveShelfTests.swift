import AVFoundation
import Foundation
import Testing

@testable import CutmanCamera

/// A drive made of a real folder, with files of the app and of others on it.
@MainActor
private final class Shelf {
    /// Opened and closed accesses.
    final class Counts: @unchecked Sendable {
        // @unchecked: touched only under `lock`.
        private let lock = NSLock()
        private var counts = (opened: 0, closed: 0)
        var now: (opened: Int, closed: Int) { lock.withLock { counts } }
        func open() { lock.withLock { counts.opened += 1 } }
        func close() { lock.withLock { counts.closed += 1 } }
    }

    let root = FileManager.default.temporaryDirectory.appendingPathComponent("shelf-\(UUID().uuidString)")
    let store: RecordingStore
    let drives = FakeDrives()
    let storage: TakeStorage
    let counts = Counts()
    let recording = Box(false)
    var notes: DriveVideoNotes
    private(set) var shelf: DriveShelf!
    /// Whole seconds: that is what every file system keeps.
    let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down) - 7200)

    init() async throws {
        store = try RecordingStore(root: root)
        try drives.plug()
        storage = TakeStorage(drives: drives, folder: root)
        notes = DriveVideoNotes(folder: root, pictures: root.appendingPathComponent("pictures"))
        open()
        try await until { !self.storage.drives.isEmpty }
    }

    var files: DriveVideoFiles {
        let (drives, counts) = (drives, counts)
        return DriveVideoFiles(store: store, notes: notes, drives: drives) { bookmark in
            // A file of a drive that is out cannot be found.
            guard !drives.drives.isEmpty, let file = ScopedFile.resolve(bookmark) else { return nil }
            return ScopedFile(file.url) { _ in
                counts.open()
                return true
            } stop: { _ in
                counts.close()
            }
        }
    }

    /// As after the app was closed and opened: from what is on the phone.
    /// - Parameter unlink: what the drive does when a file is deleted.
    func open(unlink: (@Sendable (URL) -> Int32)? = nil) {
        notes = DriveVideoNotes(folder: root, pictures: root.appendingPathComponent("pictures"))
        var files = files
        if let unlink { files.unlink = unlink }
        shelf = DriveShelf(storage: storage, files: files) { [recording] in recording.value }
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func url(_ name: String) -> URL { drives.folder("T7").appendingPathComponent(name) }
    /// Everything: Foundation keeps the «._» files to itself.
    var onDrive: [String] {
        guard let folder = opendir(drives.folder("T7").path) else { return [] }
        defer { closedir(folder) }
        var names: [String] = []
        while let entry = readdir(folder) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            names.append(name)
        }
        return names.filter { $0 != "." && $0 != ".." }.sorted()
    }

    func write(_ name: String, _ data: Data = Data([1, 2, 3]), created: Date? = nil) throws {
        try data.write(to: url(name))
        if let created {
            try FileManager.default.setAttributes([.creationDate: created], ofItemAtPath: url(name).path)
        }
    }

    /// A video of the app, recorded so many minutes after `now`.
    @discardableResult
    func add(
        _ name: String, _ minute: Double, _ data: Data = Data([1, 2, 3]), movie: URL? = nil, format: FileFormat = .log,
        take: UUID? = nil, standard: StandardWork? = nil, isFinished: Bool = true
    ) throws -> UUID {
        let start = now.addingTimeInterval(minute * 60)
        try write(name, movie.map { try Data(contentsOf: $0) } ?? data, created: start.addingTimeInterval(1))
        let kind = RecordingKind(
            format: format, isForRegia: false, take: take, drive: DriveFile(driveName: "Samsung T7", fileName: name),
            standard: standard)
        let id = try store.begin(at: start, galleryCopy: false, kind: kind).id
        store.located(id, at: ScopedFile(own: url(name)))
        if isFinished { try store.finish(id) }
        return id
    }

    func copies(_ ids: [UUID], gallery: Set<String> = []) -> DriveCopies {
        shelf.copies(of: (shelf.videos ?? []).filter { ids.contains($0.id) }) { gallery.contains($0) }
    }
    func state(_ id: UUID) -> DriveVideo.State? { shelf.videos?.first { $0.id == id }?.state }
    var isBalanced: Bool { counts.now.opened == counts.now.closed && counts.now.opened > 0 }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(2))) struct DriveShelfTests {
    @Test func onlyWhatTheAppRecordedNewestFirst() async throws {
        let rig = try await Shelf()
        defer { rig.remove() }
        let first = try rig.add("IMG_0001.MOV", 0, Data(count: 10))
        let last = try rig.add("IMG_0003.MOV", 9, Data(count: 30), format: .logProRes)
        let middle = try rig.add("IMG_0002.MOV", 5, Data(count: 20))
        for name in ["IMG_0004.MOV", "vacanze.MOV", "tesi.docx"] { try rig.write(name) }
        // The Standard on the phone, and one cut before it could be found again.
        _ = try rig.store.begin(at: rig.now, galleryCopy: false)
        _ = try rig.store.begin(
            at: rig.now, galleryCopy: false,
            kind: RecordingKind(isForRegia: false, drive: DriveFile(driveName: "Samsung T7", fileName: "IMG_0004.MOV")))
        #expect(rig.shelf.videos == nil)
        await rig.shelf.open()
        let videos = try #require(rig.shelf.videos)
        #expect(videos.map(\.id) == [last, middle, first] && videos.allSatisfy { $0.state == .ready })
        #expect(videos.map(\.bytes) == [30, 20, 10] && rig.shelf.bytes == 60)
        #expect(videos[0].format == .logProRes && videos[0].fileName == "IMG_0003.MOV")
        rig.shelf.close()
        #expect(rig.onDrive.count == 6)
        try await until { rig.isBalanced }
    }

    @Test func deletesThatFileAmongOthersWithNamesLikeIt() async throws {
        let rig = try await Shelf()
        defer { rig.remove() }
        let take = UUID()
        let id = try rig.add("IMG_0012.MOV", 0, Data(count: 500), take: take)
        let other = try rig.add("IMG_0013.MOV", 1)
        let standard = try rig.store.begin(at: rig.now, galleryCopy: false, kind: RecordingKind(take: take)).id
        try Data([1]).write(to: rig.store.movieURL(standard))
        try rig.store.finish(standard)
        let strangers = [
            "._IMG_0012.MOV", "IMG_0012 2.MOV", "IMG_0012.MOV.MOV", "IMG_00121.MOV", "IMG_0012.MP4", "XIMG_0012.MOV",
        ]
        for name in strangers { try rig.write(name, created: rig.now) }
        try FileManager.default.createDirectory(at: rig.url("IMG_0012"), withIntermediateDirectories: false)
        try rig.write("IMG_0012/IMG_0012.MOV", Data(count: 500), created: rig.now.addingTimeInterval(1))
        await rig.shelf.open()
        #expect(rig.copies([id]) == DriveCopies(toSend: 1) && rig.copies([other]) == DriveCopies(nowhere: 1))

        let result = await rig.shelf.delete([id])
        #expect(result.deleted.map(\.id) == [id] && result.kept.isEmpty && result.freedBytes == 500)
        #expect(rig.onDrive == (strangers + ["IMG_0012", "IMG_0013.MOV"]).sorted())
        #expect(FileManager.default.fileExists(atPath: rig.url("IMG_0012/IMG_0012.MOV").path))
        #expect(rig.shelf.videos?.map(\.id) == [other] && rig.shelf.deleting == nil)
        #expect(rig.store.recording(id) == nil && rig.notes[id] == nil)
        // The phone's own is as before, also after a relaunch.
        #expect(rig.store.hasMovie(standard) && rig.store.recording(standard)?.delivered == false)
        #expect(Set(try RecordingStore(root: rig.root).everything.map(\.id)) == [other, standard])
        #expect(rig.isBalanced)
    }

    /// Those of today, and the three words an older version wrote.
    @Test func everyFormatAlsoFromAnOlderNote() async throws {
        let rig = try await Shelf()
        defer { rig.remove() }
        var ids: [UUID: FileFormat] = [:]
        for (index, format) in FileFormat.every.enumerated() {
            ids[try rig.add("IMG_01\(10 + index).MOV", Double(index), format: format)] = format
        }
        for (index, word) in ["standard", "log", "logProRes"].enumerated() {
            let id = try rig.add("IMG_02\(10 + index).MOV", 100 + Double(index), format: .hdr)
            let file = rig.root.appendingPathComponent("\(id.uuidString).json")
            var item = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
            var kind = try #require(item["kind"] as? [String: Any])
            #expect(kind["format"] as? String == "hevc-hdr")
            kind["format"] = word
            item["kind"] = kind
            try JSONSerialization.data(withJSONObject: item).write(to: file)
            ids[id] = [.standard, .log, .logProRes][index]
        }
        // As after an update of the app: only what is written is known.
        let store = try RecordingStore(root: rig.root)
        let files = DriveVideoFiles(store: store, notes: rig.notes, drives: rig.drives)
        let videos = try #require(files.list()).videos
        #expect(videos.count == ids.count && videos.allSatisfy { $0.format == ids[$0.id] && $0.isDeletable })
    }

    /// The row of «File»: no picture is read, and nothing while it records.
    @Test func howManyWithoutThePage() async throws {
        let rig = try await Shelf()
        defer { rig.remove() }
        let first = try rig.add("IMG_0001.MOV", 0)
        #expect(rig.shelf.onDrive == nil)
        rig.recording.value = true
        await rig.shelf.count()
        #expect(rig.shelf.onDrive == nil && rig.counts.now.opened == 0)
        rig.recording.value = false
        await rig.shelf.count()
        #expect(rig.shelf.onDrive == 1 && rig.counts.now.opened == 1 && rig.isBalanced)
        try rig.add("IMG_0002.MOV", 1)
        try FileManager.default.removeItem(at: rig.url("IMG_0001.MOV"))
        await rig.shelf.count()
        #expect(rig.shelf.onDrive == 1 && rig.state(first) == .gone, "only what is there")
        rig.drives.pull()
        try await until { rig.storage.drives.isEmpty }
        await rig.shelf.count()
        #expect(rig.shelf.onDrive == nil)
    }

    enum Swap: CaseIterable, Sendable {
        /// Another camera gave the name again, or a computer.
        case another
        /// Cut on a computer, and saved over it: as old as before.
        case edited
        case folder, link
    }

    /// Before the app has ever looked, before the list, and after it.
    @Test(arguments: Swap.allCases, [0, 1, 2]) func anotherFileWithItsName(swap: Swap, seen: Int) async throws {
        let rig = try await Shelf()
        defer { rig.remove() }
        let id = try rig.add("IMG_0012.MOV", 0, Data(count: 500))
        // Nobody knew how big it was: only the time tells, and it is the same.
        if swap == .edited, seen == 0 { return }
        if seen > 0 { await rig.shelf.open() }
        let url = rig.url("IMG_0012.MOV")
        try FileManager.default.removeItem(at: url)
        let old = rig.now.addingTimeInterval(1)
        switch swap {
        case .another: try rig.write("IMG_0012.MOV", Data(count: 500), created: rig.now.addingTimeInterval(3601 + 90))
        case .edited: try rig.write("IMG_0012.MOV", Data(count: 400), created: old)
        case .folder:
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            try rig.write("IMG_0012.MOV/his.txt")
            try FileManager.default.setAttributes([.creationDate: old], ofItemAtPath: url.path)
        case .link:
            try rig.write("his.MOV", Data(count: 500), created: old)
            try FileManager.default.createSymbolicLink(at: url, withDestinationURL: rig.url("his.MOV"))
        }
        let before = rig.onDrive
        if seen < 2 {
            // Closed and opened again.
            rig.shelf.close()
            rig.open()
            await rig.shelf.open()
            #expect(rig.state(id) != .ready)
        }
        let result = await rig.shelf.delete([id])
        #expect(result.deleted.isEmpty && result.kept.count == 1)
        // A bookmark may not lead to what is no file at all.
        #expect(result.kept.allSatisfy { $0.why == .changed || $0.why == .gone })
        if swap == .another || swap == .edited { #expect(result.kept.first?.why == .changed && rig.state(id) == .changed) }
        #expect(await rig.shelf.file(of: id).isRefused)
        #expect(rig.onDrive == before)
        if swap == .folder { #expect(FileManager.default.fileExists(atPath: url.appendingPathComponent("his.txt").path)) }
        // Out of the list: the file stays.
        rig.shelf.forget(id)
        #expect(rig.store.recording(id) == nil && rig.shelf.videos == [] && rig.onDrive == before)
        #expect(rig.counts.now.opened == rig.counts.now.closed)
    }

    @Test func deletedFromAComputer() async throws {
        let rig = try await Shelf()
        defer { rig.remove() }
        let (gone, here) = (try rig.add("IMG_0001.MOV", 0), try rig.add("IMG_0002.MOV", 1))
        await rig.shelf.open()
        try FileManager.default.removeItem(at: rig.url("IMG_0001.MOV"))
        // Still in the list when the operator chose it.
        let result = await rig.shelf.delete([gone])
        #expect(result.kept.map(\.why) == [.gone] && rig.state(gone) == .gone && rig.state(here) == .ready)
        #expect(await rig.shelf.file(of: gone).failure == .gone)
        rig.shelf.fileClosed()
        rig.shelf.forget(here)
        #expect(rig.store.recording(here) != nil, "there is a file: only deleting it takes it away")
        rig.shelf.forget(gone)
        #expect(rig.shelf.videos?.map(\.id) == [here] && rig.store.recording(gone) == nil)
    }

    /// «Deleted» is said only of the drive that is there.
    @Test func aFileOfAnotherDriveIsNotGone() async throws {
        let rig = try await Shelf()
        defer { rig.remove() }
        let id = try rig.add("IMG_0001.MOV", 0)
        let same = ExternalDrive(id: "K2", name: "Samsung T7", freeBytes: nil, isRecommended: true)
        await rig.shelf.open()
        rig.shelf.close()
        try FileManager.default.removeItem(at: rig.url("IMG_0001.MOV"))
        #expect(rig.files.list(on: [same]).videos.isEmpty, "seen on T7, and this one only has its name")
        #expect(rig.files.list(on: rig.drives.drives).videos.map(\.state) == [.gone])
        rig.notes.forget(id)
        #expect(rig.files.list(on: [same]).videos.map(\.state) == [.gone], "nobody knows better")
        #expect(rig.files.list(on: [ExternalDrive(id: "K", name: "KINGSTON", freeBytes: nil, isRecommended: true)]).videos.isEmpty)
    }

    @Test func pulledOutInTheMiddle() async throws {
        let rig = try await Shelf()
        let drives = rig.drives
        rig.open { url in
            guard url.lastPathComponent != "IMG_0002.MOV" else {
                drives.pull()
                return EIO
            }
            return Darwin.unlink(url.path)
        }
        defer { rig.remove() }
        let ids = try (1...3).map { try rig.add("IMG_000\($0).MOV", Double(-$0)) }
        await rig.shelf.open()
        let result = await rig.shelf.delete(ids)
        #expect(result.deleted.map(\.id) == [ids[0]])
        #expect(result.kept.map(\.id) == [ids[1], ids[2]] && result.kept.allSatisfy { $0.why == .disconnected })
        #expect(rig.onDrive == ["IMG_0002.MOV", "IMG_0003.MOV"] && rig.store.originals.count == 2)
        try await until { rig.storage.drives.isEmpty }
        await rig.shelf.refresh()
        #expect(rig.shelf.videos == nil, "nothing is known of a drive that is not here")
        #expect(await rig.shelf.file(of: ids[1]).failure == .disconnected)
        rig.shelf.fileClosed()
        // Back: they are all there.
        try drives.plug()
        try await until { !rig.storage.drives.isEmpty }
        await rig.shelf.refresh()
        #expect(rig.shelf.videos?.map(\.state) == [.ready, .ready] && rig.isBalanced)
    }

    @Test func notWhileItRecords() async throws {
        let rig = try await Shelf()
        let recording = rig.recording
        defer { rig.remove() }
        let ids = try (1...2).map { try rig.add("IMG_000\($0).MOV", Double(-$0)) }
        recording.value = true
        await rig.shelf.open()
        #expect(rig.shelf.videos == nil && rig.counts.now.opened == 0, "the drive is not even read")
        #expect(await rig.shelf.file(of: ids[0]).failure == .recording)
        recording.value = false
        await rig.shelf.refresh()
        #expect(rig.shelf.videos?.count == 2)
        recording.value = true
        #expect(await rig.shelf.delete(ids).kept.map(\.why) == [.recording, .recording])
        #expect(rig.onDrive.count == 2)
        // It begins between the first and the second.
        recording.value = false
        rig.open { url in
            recording.value = true
            return Darwin.unlink(url.path)
        }
        await rig.shelf.open()
        let result = await rig.shelf.delete(ids)
        #expect(result.deleted.map(\.id) == [ids[0]] && result.kept.map(\.why) == [.recording])
        #expect(rig.onDrive == ["IMG_0002.MOV"])
    }

    @Test func notWhatTheAppIsStillUsing() async throws {
        let rig = try await Shelf()
        defer { rig.remove() }
        let writing = try rig.add("IMG_0001.MOV", 0, format: .hdr, isFinished: false)
        let owing = try rig.add(
            "IMG_0002.MOV", 1, format: FileFormat(.proRes(.lt), .log), standard: StandardWork(settings: CameraSettings(), bytesPerMinute: 1))
        await rig.shelf.open()
        #expect(rig.state(writing) == .inUse(.writing) && rig.state(owing) == .inUse(.makingStandard))
        let result = await rig.shelf.delete([writing, owing])
        #expect(result.kept.map(\.why) == [.inUse(.makingStandard), .inUse(.writing)] && rig.onDrive.count == 2)
        #expect(await rig.shelf.file(of: writing).failure == .inUse(.writing))
        rig.shelf.fileClosed()
        rig.shelf.forget(writing)
        #expect(rig.store.recording(writing) != nil)
        // Closed meanwhile: the list finds out by itself.
        try rig.store.finish(writing)
        try await until { rig.state(writing) == .ready }
        #expect(await rig.shelf.delete([writing]).deleted.count == 1)
    }

    /// The small notes outlive the movies: only what is really there counts.
    @Test func whetherItIsTheOnlyCopy() async throws {
        let rig = try await Shelf()
        defer { rig.remove() }
        let take = UUID()
        let id = try rig.add("IMG_0001.MOV", 0, take: take)
        // Without a regia the drive has the only one from the start.
        let alone = try rig.add("IMG_0002.MOV", 1, take: UUID())
        func standard() throws -> UUID {
            let id = try rig.store.begin(at: rig.now, galleryCopy: false, kind: RecordingKind(take: take)).id
            try Data([1]).write(to: rig.store.movieURL(id))
            try rig.store.finish(id)
            return id
        }
        let parts = [try standard(), try standard()]
        await rig.shelf.open()
        #expect(rig.copies([id]) == DriveCopies(toSend: 1) && rig.copies([alone]) == DriveCopies(nowhere: 1))
        // Half of it is not enough.
        try FileManager.default.removeItem(at: rig.store.movieURL(parts[1]))
        #expect(rig.store.recording(parts[1])?.state == .finished && rig.copies([id]) == DriveCopies(nowhere: 1))
        try rig.store.setGallery(parts[1], .saved(localIdentifier: "A"))
        #expect(rig.copies([id]) == DriveCopies(nowhere: 1), "deleted from Photos")
        #expect(rig.copies([id], gallery: ["A"]) == DriveCopies(toSend: 1))
        try FileManager.default.removeItem(at: rig.store.movieURL(parts[0]))
        #expect(rig.copies([id], gallery: ["A"]) == DriveCopies(nowhere: 1))
        try parts.forEach(rig.store.markDelivered)
        #expect(rig.copies([id, alone]) == DriveCopies(inRegia: 1, nowhere: 1))
    }

    /// The drive is still there, but its writer failed.
    @Test func aFileThatCouldNotBeClosed() async throws {
        let rig = try await Shelf()
        defer { rig.remove() }
        let movie = rig.root.appendingPathComponent("movie.mov")
        try await Self.makeMovie(at: movie, seconds: 1)
        let good = try rig.add("IMG_0001.MOV", 0, movie: movie, isFinished: false)
        let bad = try rig.add("IMG_0002.MOV", 1, isFinished: false)
        let open = try rig.add("IMG_0003.MOV", 2, isFinished: false)
        await rig.shelf.open()
        #expect([good, bad, open].allSatisfy { rig.state($0) == .inUse(.writing) })
        rig.shelf.close()
        // As `Take.settle` does.
        for id in [good, bad] { _ = await rig.store.recoverFailed(id) }
        rig.recording.value = true
        rig.storage.driveFileClosed?()
        try await Task.sleep(for: .milliseconds(100))
        #expect(rig.store.hasCutOnDrive && rig.store.recording(good)?.state == .recording, "not during another take")
        rig.recording.value = false
        rig.storage.driveFileClosed?()
        try await until { !rig.store.hasCutOnDrive && rig.notes[good] != nil }
        #expect(rig.store.recording(open)?.state == .recording, "nobody looks into one still open")
        // Another, with nobody to tell: the page finds out.
        let next = try rig.add("IMG_0004.MOV", 3, movie: movie, isFinished: false)
        _ = await rig.store.recoverFailed(next)
        await rig.shelf.open()
        #expect([good, bad, open, next].map(rig.state) == [.ready, .unplayable, .inUse(.writing), .ready])
        let result = await rig.shelf.delete([good, bad, open])
        #expect(Set(result.deleted.map(\.id)) == [good, bad] && result.kept.map(\.why) == [.inUse(.writing)])
        #expect(rig.onDrive == ["IMG_0003.MOV", "IMG_0004.MOV"])
    }

    /// Pulled out while the app looks into it: it is looked at another time.
    @Test func goneWhileItIsJudged() async throws {
        let rig = try await Shelf()
        defer { rig.remove() }
        let id = try rig.add("IMG_0001.MOV", 0, isFinished: false)
        _ = await rig.store.recoverFailed(id)
        let url = rig.url("IMG_0001.MOV")
        let found = await rig.store.recoverFromDrives { _ in
            try? FileManager.default.removeItem(at: url)
            return false
        }
        #expect(found.isEmpty && rig.store.recording(id)?.state == .recording && rig.store.hasCutOnDrive)
    }

    /// A drive about to go says that a good file does not play.
    @Test func judgedBadlyThenAgain() async throws {
        let rig = try await Shelf()
        defer { rig.remove() }
        let id = try rig.add("IMG_0001.MOV", 0, isFinished: false)
        _ = await rig.store.recoverFailed(id)
        #expect(await rig.store.recoverFromDrives { _ in false }.isEmpty)
        #expect(rig.store.recording(id)?.state == .broken && !rig.store.hasCutOnDrive)
        #expect(await rig.store.recoverFromDrives { _ in true }.map(\.id) == [id])
        #expect(rig.store.recording(id)?.state == .finished)
        #expect(await rig.store.recoverFromDrives { _ in false }.isEmpty)
        #expect(rig.store.recording(id)?.state == .finished, "a good one is not judged again")
    }

    /// The speed test would measure them too, and they would wait for it.
    @Test func theSpeedTestAndTheVideosTakeTurns() async throws {
        let rig = try await Shelf()
        defer { rig.remove() }
        let (shelf, storage) = (try #require(rig.shelf), rig.storage)
        let movie = rig.root.appendingPathComponent("movie.mov")
        try await Self.makeMovie(at: movie, seconds: 1)
        let id = try rig.add("IMG_0001.MOV", 0, movie: movie)
        storage.target = .drive(id: "T7", name: "Samsung T7")
        let plan = storage.plan(.logProRes, storage.conditions(regia: .byItself, hasLog: true))
        func measure() async throws -> Task<Void, Never> {
            let task = Task { await storage.measureIfNeeded(for: plan) }
            try await until { storage.testing != nil }
            return task
        }
        // The pictures can wait.
        storage.speedTest.seconds = 0.5
        let first = try await measure()
        await shelf.open()
        #expect(shelf.videos?.count == 1 && shelf.pictures.isEmpty)
        try await until { shelf.pictures[id] != nil }
        #expect(storage.speeds["T7"] != nil && storage.testing == nil)
        await first.value

        // Plugged in again: to be measured again. Who wants to watch does not wait.
        rig.drives.pull()
        try await until { storage.drives.isEmpty && storage.speeds.isEmpty }
        try rig.drives.plug()
        try await until { storage.drive != nil }
        storage.speedTest.seconds = 4
        let second = try await measure()
        let file = try await shelf.file(of: id).get()
        // Stopped, not finished: no speed is kept. A slow drive ends it a little
        // later than the half second the operator waits at most.
        await second.value
        #expect(storage.testing == nil && storage.speeds.isEmpty && rig.onDrive == ["IMG_0001.MOV"])
        await storage.measureIfNeeded(for: plan)
        #expect(storage.testing == nil && storage.speeds.isEmpty, "not while it plays")
        file.close()
        shelf.fileClosed()

        // Nor who deletes; and in the end it is measured.
        let third = try await measure()
        #expect(await shelf.delete([id]).deleted.map(\.id) == [id])
        await third.value
        #expect(storage.testing == nil && storage.speeds.isEmpty && rig.onDrive.isEmpty)
        storage.speedTest.seconds = 0.1
        await storage.measureIfNeeded(for: plan)
        #expect(storage.speeds["T7"] != nil && rig.onDrive.isEmpty)
    }

    /// It was in the list as free, and the app took it a moment ago.
    @Test func takenAfterTheList() async throws {
        let rig = try await Shelf()
        defer { rig.remove() }
        let id = try rig.add("IMG_0001.MOV", 0, isFinished: false)
        let mark = try #require(DriveFileMark(of: rig.url("IMG_0001.MOV")))
        #expect(rig.files.delete(id, mark) == .inUse(.writing) && rig.onDrive.count == 1)
    }

    @Test func aDriveThatDoesNotLetDelete() async throws {
        let rig = try await Shelf()
        defer { rig.remove() }
        let id = try rig.add("IMG_0001.MOV", 0)
        await rig.shelf.open()
        try rig.drives.setLocked(true)
        let result = await rig.shelf.delete([id])
        try rig.drives.setLocked(false)
        #expect(result.kept.map(\.why) == [.notAllowed] && rig.onDrive == ["IMG_0001.MOV"])
        #expect(rig.state(id) == .ready && rig.store.recording(id) != nil)
        let failure = try #require(DriveFailureLog(folder: rig.root).all.last)
        #expect(failure.work == .delete && failure.causes.first?.code == Int(EACCES))
        // The others go all the same.
        rig.open { $0.lastPathComponent == "IMG_0001.MOV" ? EIO : Darwin.unlink($0.path) }
        let second = try rig.add("IMG_0002.MOV", 1)
        await rig.shelf.open()
        let mixed = await rig.shelf.delete([id, second])
        #expect(mixed.kept.map(\.why) == [.failed] && mixed.deleted.map(\.id) == [second] && rig.onDrive == ["IMG_0001.MOV"])
    }

    /// The list opens no movie: neither how many nor how big they are matters.
    @Test func sixtyVideosOf20GB() async throws {
        let rig = try await Shelf()
        defer { rig.remove() }
        for index in 0..<60 {
            let name = String(format: "IMG_%04d.MOV", index)
            try rig.add(name, Double(index))
            let file = try FileHandle(forWritingTo: rig.url(name))
            try file.truncate(atOffset: 20_000_000_000)
            try file.close()
        }
        let start = ContinuousClock.now
        await rig.shelf.open()
        let took = ContinuousClock.now - start
        rig.shelf.close()
        print("60 videos in \(took)")
        #expect(took < .seconds(2) && rig.shelf.videos?.count == 60 && rig.shelf.bytes == 1_200_000_000_000)
    }

    @Test func aPictureOfEachKeptOnThePhone() async throws {
        let rig = try await Shelf()
        defer { rig.remove() }
        let movie = rig.root.appendingPathComponent("movie.mov")
        try await Self.makeMovie(at: movie, seconds: 3)
        let good = try rig.add("IMG_0001.MOV", 0, movie: movie)
        let bad = try rig.add("IMG_0002.MOV", 1)
        await rig.shelf.open()
        try await until { rig.shelf.pictures[good] != nil }
        let image = try #require(rig.shelf.pictures[good])
        #expect(max(image.width, image.height) <= Int(DriveShelf.pictureSide))
        let seconds = try #require(rig.shelf.videos?.last?.seconds)
        #expect(abs(seconds - 3) < 0.2 && rig.shelf.pictures[bad] == nil && rig.state(bad) == .ready)
        rig.shelf.close()
        #expect(rig.shelf.pictures.isEmpty)
        try await until { rig.isBalanced }

        // After a relaunch: from the phone, the drive is asked for the list only.
        rig.open()
        let before = rig.counts.now.opened
        await rig.shelf.open()
        #expect(rig.shelf.videos?.last?.seconds == seconds)
        try await until { rig.shelf.pictures[good] != nil }
        // Two of the list, and the bad one tried again.
        #expect(rig.counts.now.opened - before <= 3)
        // Being watched: the drive is for that one.
        let file = try await rig.shelf.file(of: good).get()
        #expect(rig.counts.now.opened == rig.counts.now.closed + 1)
        file.close()
        rig.shelf.fileClosed()
        _ = await rig.shelf.delete([good])
        #expect(rig.shelf.pictures.isEmpty && rig.notes.image(good) == nil, "nothing of it stays on the phone")
    }

    /// A real take on a real exFAT: the file is the one it says, from the first
    /// look on.
    @Test func aTakeOnARealExFAT() async throws {
        let image = try DiskImage(.exFAT, megabytes: 60)
        defer { image.eject() }
        let stage = try Stage()
        defer { stage.remove() }
        try stage.drives.plug(folder: image.folder)
        let recorder = try stage.recorder(.log)
        try await stage.record(0..<60, recorder)
        let outcome = await recorder.finish()
        // A busy Mac closes the file on the drive after the other.
        _ = await outcome.late?.end.value
        try stage.settle(outcome)
        let own = try #require(stage.store.originals.first)
        try Data([1]).write(to: image.folder.appendingPathComponent("IMG_0001 copia.MOV"))
        let notes = DriveVideoNotes(folder: stage.root, pictures: stage.root)
        let files = DriveVideoFiles(store: stage.store, notes: notes, drives: stage.drives)
        files.rememberNew()
        let known = try #require(notes[own.id])
        #expect(known.driveID == "T7" && known.mark.bytes > 1000)
        let listing = try #require(files.list())
        #expect(listing.videos.map(\.state) == [.ready] && listing.marks[own.id] == known.mark)
        #expect(files.delete(own.id, known.mark) == nil)
        #expect(try stage.onDrive().map(\.lastPathComponent).filter { !$0.hasPrefix(".") } == ["IMG_0001 copia.MOV"])
        #expect(stage.store.originals.isEmpty && stage.store.forRegia.count == 1)
    }

    @Test func aFileIsKnownAgain() {
        let mark = DriveFileMark(name: "IMG_0001.MOV", bytes: 9, created: 1_798_061_405.6)
        func moved(_ seconds: Double, _ bytes: Int64 = 9) -> DriveFileMark {
            DriveFileMark(name: mark.name, bytes: bytes, created: mark.created + seconds)
        }
        #expect(mark.isSame(as: mark) && moved(-1.6).isSame(as: mark), "FAT keeps every other second")
        #expect(moved(3600).isSame(as: mark) && moved(-3600 * 9).isSame(as: mark), "the summer time, another country")
        #expect(!moved(3).isSame(as: mark) && !moved(1800 + 400).isSame(as: mark) && !moved(3600 * 48).isSame(as: mark))
        #expect(!moved(0, 10).isSame(as: mark))
        #expect(!DriveFileMark(name: "IMG_0002.MOV", bytes: 9, created: mark.created).isSame(as: mark))
        let drive = DriveFile(driveName: "T7", fileName: mark.name)
        func isOf(_ start: Double) -> Bool { mark.isOf(drive, startedAt: Date(timeIntervalSince1970: mark.created + start)) }
        #expect(isOf(0) && isOf(-5) && !isOf(4) && !isOf(-61) && !isOf(-3600), "without a note an hour is another file")
    }

    /// Two pictures, the second at the end.
    static func makeMovie(at url: URL, seconds: Double) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 360])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let picture = try frame([0.5, 0.4, 0.3])
        for time in [0, seconds - 0.1] {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            #expect(adaptor.append(picture, withPresentationTime: CMTime(seconds: time, preferredTimescale: 600)))
        }
        input.markAsFinished()
        // Or the last picture lasts as long as the one before it.
        writer.endSession(atSourceTime: CMTime(seconds: seconds, preferredTimescale: 600))
        await writer.finishWriting()
        #expect(writer.status == .completed)
    }
}

private final class Box: @unchecked Sendable {
    // @unchecked: touched only under `lock`.
    private let lock = NSLock()
    private var held: Bool
    init(_ value: Bool) { held = value }
    var value: Bool { get { lock.withLock { held } } set { lock.withLock { held = newValue } } }
}

extension Result where Failure == DriveRefusal {
    fileprivate var failure: DriveRefusal? { if case .failure(let why) = self { why } else { nil } }
    fileprivate var isRefused: Bool { failure != nil }
}
