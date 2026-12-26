import Foundation
import Testing

@testable import CutmanCamera

private func temporary(_ name: String) -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)")
}

private func files(_ folder: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
}

struct ScopedFileTests {
    private final class Counter: @unchecked Sendable {
        // @unchecked: touched only under `lock`.
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func add() { lock.withLock { count += 1 } }
    }

    @Test(arguments: [0, 1, 3]) func closedOnceHoweverItEnds(closes: Int) {
        let (started, stopped) = (Counter(), Counter())
        do {
            let file = ScopedFile(
                URL(fileURLWithPath: "/a"),
                start: { _ in
                    started.add()
                    return true
                }, stop: { _ in stopped.add() })
            for _ in 0..<closes { file.close() }
            #expect(stopped.value == min(closes, 1))
        }
        #expect(started.value == 1 && stopped.value == 1)
    }

    /// iOS counts the closes: one too many takes the access from another file.
    @Test func whatDidNotOpenIsNotClosed() {
        let stopped = Counter()
        ScopedFile(URL(fileURLWithPath: "/a"), start: { _ in false }, stop: { _ in stopped.add() }).close()
        #expect(stopped.value == 0)
    }

    @Test func foundAgain() throws {
        let url = temporary("found")
        try Data([1]).write(to: url)
        let bookmark = try #require(ScopedFile(own: url).bookmark())
        #expect(ScopedFile.resolve(bookmark)?.url.lastPathComponent == url.lastPathComponent)
        try FileManager.default.removeItem(at: url)
        #expect(ScopedFile.resolve(bookmark) == nil)
    }
}

@Suite(.serialized) struct DriveSpeedTests {
    private func test(_ drives: FakeDrives, _ folder: URL, seconds: Double = 0.2) throws -> DriveSpeedTest {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var test = DriveSpeedTest(drives: drives, folder: folder)
        test.seconds = seconds
        test.maxBytes = 64 * 1024 * 1024
        return test
    }

    @Test func measuresAndLeavesNothing() async throws {
        let (drives, folder) = (FakeDrives(), temporary("speed"))
        defer { try? FileManager.default.removeItem(at: folder) }
        try drives.plug()
        #expect(try await test(drives, folder).run(on: "T7").bytesPerSecond > 0)
        #expect(files(drives.folder("T7")).isEmpty && files(folder).isEmpty && drives.scoped == (1, 1))
        await #expect(throws: DriveError.missing) { try await test(drives, folder).run(on: "other") }
        try drives.plug(free: ExternalDrive.reserve)
        await #expect(throws: DriveError.full) { try await test(drives, folder).run(on: "T7") }
    }

    private func createdInNote(_ notes: Data) throws -> Double {
        let list = try #require(try JSONSerialization.jsonObject(with: notes) as? [[String: Any]])
        return try #require(list.first?["created"] as? Double)
    }

    /// Cancelled, then killed: the state of the disk half-way is put back.
    @Test func cancelledOrKilledItLeavesOnlyWhatIsNotOurs() async throws {
        let (drives, folder) = (FakeDrives(), temporary("speed"))
        defer { try? FileManager.default.removeItem(at: folder) }
        try drives.plug()
        let video = drives.folder("T7").appendingPathComponent("IMG_9999.MOV")
        try Data([1]).write(to: video)
        var long = try test(drives, folder, seconds: 20)
        long.maxBytes = 4 * 1000 * 1000 * 1000
        let running = Task { [long] in try await long.run(on: "T7") }
        try await until { FileManager.default.fileExists(atPath: long.notes.path) }
        let notes = try Data(contentsOf: long.notes)
        let ours = try #require(files(drives.folder("T7")).first { $0.hasSuffix(DriveScratch.fileExtension) })
        running.cancel()
        await #expect(throws: CancellationError.self) { try await running.value }
        #expect(files(drives.folder("T7")) == ["IMG_9999.MOV"] && files(folder).isEmpty)

        // Killed: the file is still there, as old as the note says.
        let left = drives.folder("T7").appendingPathComponent(ours)
        let created = Date(timeIntervalSince1970: try createdInNote(notes))
        func leave(_ bytes: Data = Data([1]), created: Date) throws {
            try notes.write(to: long.notes)
            try bytes.write(to: left)
            try FileManager.default.setAttributes([.creationDate: created], ofItemAtPath: left.path)
        }
        try leave(created: created)
        long.scratch.cleanUp()
        #expect(files(drives.folder("T7")) == ["IMG_9999.MOV"] && files(folder).isEmpty)

        // Something else with that name: it stays, and is not looked at again.
        func stays(after test: DriveSpeedTest) throws {
            test.scratch.cleanUp()
            #expect(files(drives.folder("T7")) == [ours, "IMG_9999.MOV"].sorted() && files(folder).isEmpty)
            try FileManager.default.removeItem(at: left)
        }
        try leave(created: created.addingTimeInterval(-3600))
        try stays(after: long)
        var small = long
        small.maxBytes = 0
        try leave(Data(count: DriveSpeedTest.chunkBytes + 1), created: created)
        try stays(after: small)
        try notes.write(to: long.notes)
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: false)
        try Data([1]).write(to: left.appendingPathComponent("his.txt"))
        try FileManager.default.setAttributes([.creationDate: created], ofItemAtPath: left.path)
        // The bookmark of a file may not lead to a folder: then the note waits.
        long.scratch.cleanUp()
        #expect(files(left) == ["his.txt"])
        try FileManager.default.removeItem(at: left)

        // The drive is not here: remembered for when it is.
        try notes.write(to: long.notes)
        long.scratch.cleanUp()
        #expect(files(folder) == ["drive-speed-test.json"])
    }

    @Test func enoughForProRes() throws {
        #expect(DriveSpeed.proRes(.hq, .uhd4K, fps: 30) == 110_500_000)
        #expect(DriveSpeed(bytesPerSecond: 111e6).refusal(.hq, .uhd4K, fps: 30) == nil)
        #expect(
            DriveSpeed(bytesPerSecond: 40e6).refusal(.hq, .uhd4K, fps: 30)
                == "Troppo lento per il ProRes HQ 4K 30: scrive 40 MB al secondo, ne servono 111. Usa un altro supporto, o un formato più leggero.")
        #expect(DriveSpeed(bytesPerSecond: 40e6).refusal(.hq, .hd1080, fps: 30) == nil)
        #expect(DriveSpeed(bytesPerSecond: 40e6).refusal(.proxy, .uhd4K, fps: 30) == nil, "the kind counts")
        // Above 4K 30 what Apple asks, of any kind.
        #expect(DriveSpeed(bytesPerSecond: 219e6).refusal(.proxy, .uhd4K, fps: 60)?.contains("ne servono 220") == true)
        #expect(DriveSpeed(bytesPerSecond: 439e6).refusal(.lt, .uhd4K, fps: 120)?.contains("ne servono 440") == true)
        // 4K 60 in HQ writes a hair more than that.
        #expect(DriveSpeed(bytesPerSecond: 221e6).refusal(.hq, .uhd4K, fps: 60) == nil)
        #expect(DriveSpeed(bytesPerSecond: 200e6).refusal(.hq, .hd1080, fps: 120) == nil)
    }
}

@MainActor struct TakeStorageTests {
    private let folder = temporary("storage")
    private let onDrive = SaveTarget.drive(id: "T7", name: "Samsung T7")

    private func storage(_ drives: FakeDrives) throws -> TakeStorage {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let storage = TakeStorage(drives: drives, folder: folder, target: onDrive)
        storage.speedTest.seconds = 0.1
        storage.speedTest.maxBytes = 32 * 1024 * 1024
        return storage
    }

    @Test func drivesComeAndGo() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let drives = FakeDrives()
        let storage = try storage(drives)
        var appeared = 0
        storage.driveAppeared = { appeared += 1 }
        #expect(storage.drives.isEmpty)
        let now = storage.conditions(regia: .byItself, hasLog: true)
        #expect(storage.plan(.log, now).notice == .driveNotReady(.missing, then: .regia))
        try drives.plug()
        try await until { storage.drive != nil }
        #expect(appeared == 1 && storage.plan(.log, now).notice == nil)
        drives.pull()
        try await until { storage.drive == nil }
        #expect(appeared == 1 && storage.target == onDrive, "the choice stays for when it is back")
        drives.access = .notAsked
        storage.refresh()
        #expect(storage.access == .notAsked)
        await storage.allowDrives()
        #expect(storage.access == .granted)
    }

    @Test func measuredOnceAndOnlyForProRes() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let drives = FakeDrives()
        try drives.plug()
        let storage = try storage(drives)
        try await until { storage.drive != nil }
        let now = storage.conditions(regia: .byItself, hasLog: true)
        await storage.measureIfNeeded(for: storage.plan(.log, now))
        #expect(drives.scoped.started == 0)
        let proRes = storage.plan(.logProRes, now)
        await storage.measureIfNeeded(for: proRes)
        await storage.measureIfNeeded(for: proRes)
        #expect(drives.scoped == (1, 1) && storage.speeds["T7"] != nil && storage.testing == nil)
        drives.pull()
        try await until { storage.speeds.isEmpty }
    }

    @Test func theShorterSpaceCounts() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let drives = FakeDrives()
        let rates = FormatRates(nominal: 100_000_000, measured: [.log: 200_000_000], resolution: .uhd4K, fps: 30)
        try drives.plug(free: ExternalDrive.reserve + 200_000_000 * 5)
        let storage = try storage(drives)
        try await until { storage.drive != nil }
        let alone = storage.plan(.log, storage.conditions(regia: .notInUse, hasLog: true))
        #expect(storage.minutesLeft(alone, freeBytes: 500_000_000_000, rates: rates) == 5)
        let both = storage.plan(.log, storage.conditions(regia: .byItself, hasLog: true))
        #expect(storage.minutesLeft(both, freeBytes: 500_000_000_000, rates: rates) > 2000, "the regia's goes on")
        #expect(storage.minutesLeft(both, freeBytes: 0, rates: rates) == 0)
    }

    @Test func aStopIsToldUntilTheNextTake() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let drives = FakeDrives()
        try drives.plug()
        let storage = try storage(drives)
        let store = try RecordingStore(root: folder.appendingPathComponent("store"))
        let rates = FormatRates(nominal: 100, resolution: .uhd4K, fps: 30)
        try await until { storage.drive != nil }
        let now = storage.conditions(regia: .byItself, hasLog: true)
        let take = await storage.take(.log, now, settings: CameraSettings(), rates: rates, store: store)
        #expect(storage.takeNotice == nil)
        storage.began()
        take.secondStopped(.init(cause: .disconnected, seconds: 80))
        try await until { storage.takeNotice != nil }
        #expect(storage.takeNotice?.title == "Supporto scollegato")
        // The words of the sketch.
        #expect(storage.takeNotice?.detail == "La ripresa continua. Il file Log si ferma a 1:20.")
        _ = await storage.take(.log, now, settings: CameraSettings(), rates: rates, store: store)
        #expect(storage.takeNotice == nil)
        // Of the take before: not about this one.
        take.secondStopped(.init(cause: .full, seconds: 90))
        try await Task.sleep(for: .milliseconds(30))
        #expect(storage.takeNotice == nil && storage.secondStop == nil && storage.earlierNotice == nil, "said already")
    }

    /// The drive closes the file of a take while the next one is recorded.
    @Test func theTakeBeforeIsToldToo() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let drives = FakeDrives()
        try drives.plug()
        let storage = try storage(drives)
        try await until { storage.drive != nil }
        let store = try RecordingStore(root: folder.appendingPathComponent("store"))
        let now = storage.conditions(regia: .byItself, hasLog: true)
        let rates = FormatRates(nominal: 100, resolution: .uhd4K, fps: 30)
        func next() async -> Take { await storage.take(.log, now, settings: CameraSettings(), rates: rates, store: store) }
        let first = await next()
        storage.began()
        let second = await next()
        var outcome = TakeRecorder.Outcome()
        outcome.dropped = 12
        storage.closed(first, outcome)
        #expect(storage.takeNotice == nil && storage.earlierNotice == .framesLost(12, .log))
        #expect(storage.earlierNotice?.ofEarlierTake.title == "Ripresa precedente: 12 fotogrammi persi")
        _ = await next()
        #expect(storage.earlierNotice == nil)
        outcome.stopped = .init(cause: .disconnected, seconds: 80)
        storage.closed(second, outcome)
        #expect(storage.takeNotice == nil)
        #expect(storage.earlierNotice?.ofEarlierTake.detail == "Il file Log è salvo fino a 1:20.")
    }

    /// Why it did not open may be known a second later, under the next take.
    @Test func aStartThatFailedLeftNoFile() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let drives = FakeDrives()
        try drives.plug()
        let storage = try storage(drives)
        try await until { storage.drive != nil }
        let store = try RecordingStore(root: folder.appendingPathComponent("store"))
        let now = storage.conditions(regia: .notInUse, hasLog: true)
        let rates = FormatRates(nominal: 100, resolution: .uhd4K, fps: 30)
        func next() async -> Take { await storage.take(.log, now, settings: CameraSettings(), rates: rates, store: store) }
        let failed = await next()
        storage.didNotBegin(failed)
        #expect(storage.isDriveShut && storage.takeNotice == .driveDidNotOpen)
        let recorded = await next()
        #expect(!storage.isDriveShut)
        storage.began()
        failed.secondStopped(.init(cause: .failed, seconds: 0))
        try await Task.sleep(for: .milliseconds(30))
        #expect(storage.earlierNotice == nil && storage.takeNotice == nil && storage.secondStop == nil)
        // Nor of unplugging: the drive is in use, and nothing was closed there.
        #expect(storage.driveWord == nil && storage.takeDriveWord() == nil && storage.closingNotice == nil)
        // One that did begin is told, however late.
        storage.ended(recorded, TakeRecorder.Outcome())
        #expect(storage.driveWord == nil, "closed with its take: nobody was told to wait")
        _ = await next()
        recorded.secondStopped(.init(cause: .full, seconds: 90))
        try await until { storage.earlierNotice != nil }
        #expect(storage.earlierNotice?.ofEarlierTake.detail == "Il file Log è salvo fino a 1:30.")
    }

    /// The operator hears of holes in his file, not of a file that began late.
    @Test func whatTheOtherFileLost() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let drives = FakeDrives()
        try drives.plug()
        let storage = try storage(drives)
        try await until { storage.drive != nil }
        let store = try RecordingStore(root: folder.appendingPathComponent("store"))
        let now = storage.conditions(regia: .byItself, hasLog: true)
        let rates = FormatRates(nominal: 100, resolution: .uhd4K, fps: 30)
        let take = await storage.take(.log, now, settings: CameraSettings(), rates: rates, store: store)
        storage.began()
        var outcome = TakeRecorder.Outcome()
        storage.ended(take, outcome)
        #expect(storage.takeNotice == nil)
        outcome.dropped = 12
        storage.ended(take, outcome)
        #expect(storage.takeNotice?.detail == "Il tuo file Log ha perso 12 fotogrammi.")
        #expect(StorageNotice.framesLost(1, .log).detail == "Il tuo file Log ha perso 1 fotogramma.")
    }

    /// What `DriveWord` is told, and that it is said once.
    @Test func mayItBeUnplugged() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let drives = FakeDrives()
        try drives.plug()
        let storage = try storage(drives)
        try await until { storage.drive != nil }
        let store = try RecordingStore(root: folder.appendingPathComponent("store"))
        let now = storage.conditions(regia: .byItself, hasLog: true)
        let rates = FormatRates(nominal: 100, resolution: .uhd4K, fps: 30)
        func next() async -> Take { await storage.take(.log, now, settings: CameraSettings(), rates: rates, store: store) }
        var late = TakeRecorder.Outcome()
        late.late = .init(seconds: 1, end: Task { .init() })
        func isEnded(_ take: Take, _ cause: SecondFile.StopCause? = nil) {
            var outcome = TakeRecorder.Outcome()
            outcome.stopped = cause.map { .init(cause: $0, seconds: 1) }
            storage.closed(take, outcome)
        }
        // Closed while the next one is written: not yet.
        let first = await next()
        storage.began()
        storage.ended(first, late)
        #expect(storage.driveWord == .doNotUnplug && storage.takeDriveWord() == nil)
        let second = await next()
        storage.began()
        isEnded(first)
        #expect(storage.driveWord == nil && storage.takeDriveWord() == nil)
        storage.ended(second, .init())
        #expect(storage.takeDriveWord() == .savedAndFree && storage.takeDriveWord() == nil)
        storage.putBack(.savedAndFree)
        #expect(storage.takeDriveWord() == .savedAndFree)
        // Pulled out while the next one is on the phone.
        let third = await next()
        storage.began()
        storage.ended(third, late)
        storage.target = .gallery
        let onPhone = await next()
        storage.began()
        isEnded(third, .disconnected)
        #expect(storage.earlierNotice?.title == "Supporto scollegato" && storage.takeDriveWord() == nil)
        storage.ended(onPhone, .init())
        storage.target = .drive(id: "T7", name: "Samsung T7")
        // It did not close well.
        let last = await next()
        storage.began()
        storage.ended(last, late)
        isEnded(last, .failed)
        #expect(storage.takeNotice?.title == "File interrotto da un errore" && storage.takeDriveWord() == .free)
    }

    /// iOS reads the free space from the drive itself.
    @Test func aDriveThatDoesNotSayHowMuchIsFree() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let drives = FakeDrives()
        try drives.plug(free: 5_000_000_000)
        let storage = try storage(drives)
        try await until { storage.drive != nil }
        drives.hang(.listing)
        try drives.plug(free: 6_000_000_000)
        // Would never come back.
        for _ in 0..<5 { storage.refresh() }
        #expect(storage.drive?.freeBytes == 5_000_000_000, "the last one known")
        drives.release()
        try await until { storage.drive?.freeBytes == 6_000_000_000 }
    }

    /// The Log on the phone has stopped: its share is free for the regia's.
    @Test func theSpaceOfAFileThatStopped() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = try storage(FakeDrives())
        storage.target = .gallery
        let rates = FormatRates(nominal: 100_000_000, measured: [.log: 200_000_000], resolution: .uhd4K, fps: 30)
        let both = storage.plan(.log, storage.conditions(regia: .byItself, hasLog: true))
        #expect(both.second?.place == .phone)
        // 10 minutes recorded: 1 GB of parts still to make, 2 GB of Log to copy.
        let free = SpaceBudget.reserve + 1_000_000_000 + 2_000_000_000 + 200_000_000 * 5
        #expect(Int(storage.minutesLeft(both, freeBytes: free, rates: rates, recordedMinutes: 10)) == 1)
        let stop = SecondFile.Stop(cause: .phoneTooSlow, seconds: 600)
        #expect(storage.minutesLeft(both, freeBytes: free, rates: rates, recordedMinutes: 10, stopped: stop) == 5)
        #expect(both.phoneSpace(freeBytes: free, rates: rates, stopped: stop).writtenPerMinute == rates[.standard])
    }

    @Test func everyNoticeHasItsWords() {
        let causes: [SecondFile.StopCause] = [.disconnected, .full, .tooSlow, .phoneTooSlow, .failed]
        for goesOn in [true, false] {
            let notices = causes.map { StorageNotice.secondStopped($0, .log, seconds: 3, goesOn: goesOn) }
            #expect(Set(notices.map(\.title)).count == causes.count)
            #expect(notices.allSatisfy { $0.detail.contains("0:03") && $0.detail.contains("continua") == goesOn })
        }
        // Every one says a title and what to do, or what happens.
        let others: [StorageNotice] = [
            .driveNotReady(.busy, then: .regia), .driveNotReady(.busy, then: .gallery(.log)),
            .driveNotReady(.notWritable, then: .gallery(.log)), .openingDrive, .driveDidNotOpen, .standardMissing(kept: nil), .standardMissing(kept: .log), .stillWriting,
        ]
        #expect(others.allSatisfy { !$0.title.isEmpty && !$0.detail.contains("adesso") })
        // Whether the regia gets the Standard depends on «Invio automatico».
        let unsure = causes.map { StorageNotice.secondStopped($0, .log, seconds: 3, goesOn: true) } + others.dropFirst()
        #expect(unsure.allSatisfy { !($0.title + $0.detail).contains("regia") })
        #expect(StorageNotice.clock(.nan) == "0:00" && StorageNotice.clock(3725) == "62:05")
    }
}

struct TwoFilesStoreTests {
    private let root = temporary("two")
    private let date = Date(timeIntervalSince1970: 1_798_061_405)

    private func pair(_ store: RecordingStore) throws -> (regia: StoredRecording, log: StoredRecording) {
        let take = UUID()
        let regia = try store.begin(at: date, galleryCopy: false, kind: RecordingKind(take: take))
        let log = try store.begin(
            at: date, galleryCopy: true, kind: RecordingKind(format: .log, isForRegia: false, take: take))
        for item in [regia, log] {
            try Data([1]).write(to: store.movieURL(item.id))
            try store.finish(item.id)
        }
        return (regia, log)
    }

    /// The copy of a Log is made and tried again like any other: whoever makes
    /// copies must see it, whoever sends must not.
    @Test func everythingAndForTheRegia() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try RecordingStore(root: root)
        let (regia, log) = try pair(store)
        try store.setGallery(log.id, .failed)
        #expect(Set(store.everything.map(\.id)) == [regia.id, log.id] && store.forRegia.map(\.id) == [regia.id])
        #expect(!store.freeIfSafe(log.id) && !store.freeIfInGallery(log.id) && store.hasMovie(log.id))
        try store.setGallery(log.id, .saved(localIdentifier: "A/L0"))
        #expect(store.freeIfSafe(log.id))
    }

    /// The launch and a drive that appears may look at the same moment.
    @Test func twoLooksAtOnce() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let item = try RecordingStore(root: root).begin(at: date, galleryCopy: false)
        let store = try RecordingStore(root: root)
        try Data([1]).write(to: store.movieURL(item.id))
        let slow: @Sendable (URL) async -> Bool = { _ in
            try? await Task.sleep(for: .milliseconds(100))
            return true
        }
        async let first = store.recover(isPlayable: slow)
        async let second = store.recover(isPlayable: slow)
        #expect(await first.count + second.count == 1)
    }

    /// Killed before the file on the drive could be found again: its name is
    /// said, once.
    @Test(arguments: [true, false]) func aFileOfTheFirstSecond(killed: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let before = try RecordingStore(root: root)
        var kind = RecordingKind(format: .log, isForRegia: false)
        kind.drive = DriveFile(driveName: "Samsung T7", fileName: "IMG_0007.MOV")
        let item = try before.begin(at: date, galleryCopy: false, kind: kind)
        if !killed { #expect(await before.recoverFailed(item.id) == nil) }
        let store = try RecordingStore(root: root)
        #expect(await store.recover().isEmpty)
        #expect(store.lostOnDrive.map(\.kind.drive?.fileName) == ["IMG_0007.MOV"])
        let later = try RecordingStore(root: root)
        #expect(await later.recover().isEmpty && later.lostOnDrive.isEmpty)
        #expect(later.recording(item.id)?.state == .broken)
    }

    @Test func theLogIsNeverForTheQueue() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try RecordingStore(root: root)
        let (regia, log) = try pair(store)
        #expect(store.forRegia.map(\.id) == [regia.id] && store.originals.map(\.id) == [log.id])
        try store.setGallery(log.id, .started(localIdentifier: "A/L0"))
        #expect(!store.freeIfSafe(log.id))
        // The Log in the gallery stands for the Standard of its take.
        #expect(store.recording(copiedAs: "A/L0")?.id == regia.id)
        try store.setGallery(log.id, .saved(localIdentifier: "A/L0"))
        #expect(store.freeIfSafe(log.id) && !store.hasMovie(log.id))
        #expect(store.hasMovie(regia.id), "the regia does not have it yet")
        #expect(try RecordingStore(root: root).originals.first?.kind == log.kind)
    }

    /// An unknown kind is not sent and not deleted.
    @Test func aKindOfAnotherVersion() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let item = try pair(RecordingStore(root: root)).regia
        let file = root.appendingPathComponent("\(item.id.uuidString).json")
        var raw = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        raw["kind"] = "later"
        try JSONSerialization.data(withJSONObject: raw).write(to: file)
        let store = try RecordingStore(root: root)
        #expect(store.forRegia.isEmpty && store.originals.count == 2)
        #expect(!store.freeIfSafe(item.id))
    }

    /// Killed after the first of two files got its name.
    @Test func adoptingIsCutInTheMiddle() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let before = try RecordingStore(root: root)
        let work = StandardWork(settings: CameraSettings(), bytesPerMinute: 1)
        var log = try before.begin(
            at: date, galleryCopy: true,
            kind: RecordingKind(format: .log, isForRegia: false, take: UUID(), standard: work))
        try Data([9]).write(to: before.movieURL(log.id))
        try before.setGallery(log.id, .saved(localIdentifier: "A/L0"))
        try before.finish(log.id)
        #expect(!before.freeIfSafe(log.id), "it is still needed")
        let made = [UUID(), UUID()]
        log = try #require(before.recording(log.id))
        log.kind.standard?.made = made
        try JSONEncoder().encode(log).write(to: root.appendingPathComponent("\(log.id.uuidString).json"))
        try Data([1]).write(to: before.movieURL(made[0]))
        try Data([2]).write(to: before.unfinishedStandard(log.id, 1))

        let store = try RecordingStore(root: root)
        let found = await StandardMaker(store: store) { _ in { $0 } }.makeAll()
        #expect(found.map(\.id) == made && found.allSatisfy { $0.kind.isForRegia && $0.state == .finished })
        #expect(try made.map { try Data(contentsOf: store.movieURL($0)) } == [Data([1]), Data([2])])
        #expect(store.owingStandard.isEmpty && !store.hasMovie(log.id), "the gallery has the Log")
        #expect(await StandardMaker(store: store) { _ in { $0 } }.makeAll().isEmpty)
    }

    /// Cut on a drive that is not here now: judged when it is back.
    @Test func aCutFileOnADriveWaits() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (before, movie) = (try RecordingStore(root: root), temporary("drive"))
        var kind = RecordingKind(format: .log, isForRegia: false)
        kind.drive = DriveFile(driveName: "Samsung T7", fileName: "IMG_0001.MOV")
        let item = try before.begin(at: date, galleryCopy: false, kind: kind)
        try Data([1]).write(to: movie)
        before.located(item.id, at: ScopedFile(own: movie))
        try FileManager.default.removeItem(at: movie)
        let store = try RecordingStore(root: root)
        #expect(await store.recover { _ in true }.isEmpty)
        #expect(await store.recoverFromDrives { _ in true }.isEmpty)
        #expect(store.recording(item.id)?.state == .recording)
        try Data([1]).write(to: movie)
        defer { try? FileManager.default.removeItem(at: movie) }
        #expect(await store.recoverFromDrives { _ in true }.map(\.id) == [item.id])
        #expect(FileManager.default.fileExists(atPath: movie.path))
    }
}
