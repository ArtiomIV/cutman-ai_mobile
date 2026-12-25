import AVFoundation
import Foundation
import Testing

@testable import CutmanCamera

private func files(_ folder: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
}

private func until(isolation: isolated (any Actor)? = #isolation, _ isTrue: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(20)
    while !isTrue(), Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
    #expect(isTrue())
}

struct ErrorCauseTests {
    private func cocoa(_ code: Int, under error: (any Error)? = nil) -> NSError {
        NSError(domain: NSCocoaErrorDomain, code: code, userInfo: error.map { [NSUnderlyingErrorKey: $0] })
    }

    @Test func theWholeChain() {
        let chain = ErrorCause.chain(
            NSError(
                domain: AVFoundationErrorDomain, code: -11823,
                userInfo: [NSLocalizedDescriptionKey: "Cannot Save", NSUnderlyingErrorKey: cocoa(642, under: POSIXError(.EROFS))]))
        #expect(chain.map(\.code) == [-11823, 642, Int(EROFS)] && chain.first?.text == "Cannot Save")
        #expect(chain.map(\.domain) == [AVFoundationErrorDomain, NSCocoaErrorDomain, NSPOSIXErrorDomain])
        #expect(ErrorCause.chain(DriveError.noFile).first?.text == "noFile")
        #expect(ErrorCause.chain(MovieWriterError.cannotStart("video settings")).first?.text.contains("video settings") == true)
    }

    /// A writer says what iOS said, whatever it makes of it.
    @Test func theWriterKeepsIt() {
        let full = NSError(domain: AVFoundationErrorDomain, code: AVError.diskFull.rawValue)
        guard case .noSpace = MovieWriterError(full, "") else { return #expect(Bool(false), "full") }
        #expect(ErrorCause.chain(MovieWriterError(full, "")).map(\.code) == [AVError.diskFull.rawValue])
        let other = NSError(domain: AVFoundationErrorDomain, code: -11800, userInfo: [NSUnderlyingErrorKey: POSIXError(.EIO)])
        #expect(ErrorCause.chain(MovieWriterError(other, "")).map(\.code) == [-11800, Int(EIO)])
    }

    @Test func onlyWhatMeansReadOnly() {
        #expect(ErrorCause.chain(POSIXError(.EROFS)).isReadOnlyDrive)
        #expect(ErrorCause.chain(cocoa(4, under: cocoa(642))).isReadOnlyDrive)
        for other in [cocoa(513, under: POSIXError(.EPERM)), cocoa(640), cocoa(4), POSIXError(.EIO) as NSError] {
            #expect(!ErrorCause.chain(other).isReadOnlyDrive)
        }
        // The number of EROFS, of something else.
        #expect(!ErrorCause.chain(NSError(domain: NSOSStatusErrorDomain, code: Int(EROFS))).isReadOnlyDrive)
    }
}

struct DriveVolumeTests {
    @Test func whereAFileMustEnd() {
        func volume(_ maximum: Int?) -> DriveVolume { DriveVolume(maximumFileSize: maximum) }
        for none in [nil, 0, -1, Int.min, 999_999_999] {
            #expect(volume(none).fileLimit == .max && volume(none).hasOddMaximum == (none != nil))
        }
        #expect(volume(1_000_000_000).fileLimit == 950_000_000 && !volume(1_000_000_000).hasOddMaximum)
        #expect(volume(4_294_967_295).fileLimit == 4_080_218_931, "FAT32")
        #expect(volume(.max).fileLimit > 8_000_000_000_000_000_000 && !volume(.max).hasOddMaximum)
    }

    /// One of them is read-only on an iPhone.
    @Test func neverThePhonesOwn() {
        #expect(DriveVolume(of: URL(fileURLWithPath: "/System/nothing/IMG_0001.MOV")) == nil)
        #expect(DriveVolume(of: FileManager.default.temporaryDirectory.appendingPathComponent("IMG_0001.MOV")) == nil)
    }

    @Test func aRealFAT32() throws {
        let image = try DiskImage(.fat32, megabytes: 80)
        let volume = try #require(DriveVolume(of: image.folder.appendingPathComponent("DCIM/100/IMG_0001.MOV")))
        #expect(volume.isReadOnly == false && volume.format?.contains("FAT32") == true, "\(volume)")
        #expect(volume.fileLimit > 3_900_000_000 && volume.fileLimit < 4_294_967_295, "\(volume)")
    }
}

struct DriveFailureLogTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("log-\(UUID().uuidString)")

    @Test func theLastTwenty() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let log = DriveFailureLog(folder: folder)
        #expect(log.all.isEmpty)
        let whole = DriveFailure(
            date: Date(timeIntervalSince1970: 1_798_061_405), work: .take, stage: .start,
            causes: ErrorCause.chain(POSIXError(.EROFS)), format: .standard, size: "1920x1080", fps: 60,
            volume: DriveVolume(format: "NTFS", isReadOnly: true, maximumFileSize: 0))
        log.add(whole)
        #expect(log.all == [whole])
        for fps in 1...24 { log.add(DriveFailure(work: .speedTest, stage: .write, fps: fps)) }
        #expect(log.all.map(\.fps) == Array(5...24))
        // From more than one queue at a time.
        await withTaskGroup(of: Void.self) { group in
            for fps in 101...120 { group.addTask { log.add(DriveFailure(work: .writeCheck, stage: .create, fps: fps)) } }
        }
        #expect(Set(log.all.compactMap(\.fps)) == Set(101...120))
    }
}

/// `TakeStorage` with a drive that can or cannot be written.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct WriteCheckTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("check-\(UUID().uuidString)")
    private let drives = FakeDrives()
    private var log: DriveFailureLog { DriveFailureLog(folder: folder) }

    private func storage() async throws -> TakeStorage {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let storage = TakeStorage(drives: drives, folder: folder, target: .drive(id: "T7", name: "Samsung T7"))
        try await until { storage.drive != nil }
        return storage
    }

    private func notice(_ storage: TakeStorage, _ regia: RegiaUse = .byItself) -> StorageNotice? {
        storage.plan(.standard, storage.conditions(regia: regia, hasLog: true)).notice
    }

    private func replug(_ storage: TakeStorage) async throws {
        drives.pull()
        try await until { storage.drive == nil }
        try drives.plug()
        try await until { storage.drive != nil }
    }

    @Test func aGoodDriveIsLeftAsItWas() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try drives.plug()
        let video = drives.folder("T7").appendingPathComponent("IMG_0900.MOV")
        try Data([1]).write(to: video)
        let storage = try await storage()
        for _ in 0..<3 { await storage.checkIfNeeded() }
        #expect(drives.scoped == (1, 1), "once")
        #expect(files(drives.folder("T7")) == ["IMG_0900.MOV"] && files(folder).isEmpty)
        #expect(storage.notWritable.isEmpty && notice(storage) == nil && storage.testing == nil)
        try await replug(storage)
        await storage.checkIfNeeded()
        #expect(drives.scoped == (2, 2), "once for every time it is plugged in")
    }

    /// The error says it, or the volume does.
    @Test(arguments: [true, false]) func aReadOnlyDrive(isSaidByTheError: Bool) async throws {
        defer {
            try? drives.setLocked(false)
            try? FileManager.default.removeItem(at: folder)
        }
        try drives.plug()
        if isSaidByTheError {
            drives.refusal = CocoaError(.fileWriteVolumeReadOnly)
        } else {
            try drives.setLocked(true)
            drives.describe(as: DriveVolume(format: "NTFS", isReadOnly: true))
        }
        let storage = try await storage()
        await storage.checkIfNeeded()
        #expect(storage.notWritable == ["T7": isSaidByTheError ? DriveVolume() : DriveVolume(format: "NTFS", isReadOnly: true)])
        #expect(notice(storage) == .driveNotReady(.notWritable, then: .regia))
        #expect(notice(storage, .byHand) == .driveNotReady(.notWritable, then: .gallery(.standard)))
        #expect(notice(storage, .notInUse) == .driveNotReady(.notWritable, then: .gallery(.standard)))
        let failure = try #require(log.all.first)
        #expect(failure.work == .writeCheck && failure.stage == (isSaidByTheError ? .newFile : .create))
        #expect(!failure.causes.isEmpty && failure.volume?.format == (isSaidByTheError ? nil : "NTFS"))
        // Formatted meanwhile.
        try drives.setLocked(false)
        drives.refusal = nil
        drives.describe(as: DriveVolume(format: "ExFAT", isReadOnly: false))
        try await replug(storage)
        #expect(storage.notWritable.isEmpty && notice(storage) == nil)
        await storage.checkIfNeeded()
        #expect(storage.notWritable.isEmpty && log.all.count == 1)
    }

    /// Written down, and the take may try.
    @Test(arguments: [true, false]) func anotherReasonDoesNotBlock(hasPath: Bool) async throws {
        defer {
            try? drives.setLocked(false)
            try? FileManager.default.removeItem(at: folder)
        }
        try drives.plug()
        if hasPath { try drives.setLocked(true) } else { drives.refusal = POSIXError(.EIO) }
        let storage = try await storage()
        for _ in 0..<2 { await storage.checkIfNeeded() }
        #expect(storage.notWritable.isEmpty && storage.busy.isEmpty && notice(storage) == nil)
        #expect(log.all.map(\.stage) == [hasPath ? .create : .newFile])
        #expect(log.all.first?.causes.last?.code == Int(hasPath ? EACCES : EIO))
    }

    /// What it answers then is about nothing that is there.
    @Test func pulledOutDuringTheCheck() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try drives.plug()
        let storage = try await storage()
        drives.hang()
        let check = Task { await storage.checkIfNeeded() }
        try await until { drives.waiting == 1 }
        drives.pull()
        try await until { storage.drive == nil }
        drives.refusal = POSIXError(.EROFS)
        try drives.plug()
        try await until { storage.drive != nil }
        drives.release()
        await check.value
        #expect(storage.notWritable.isEmpty, "of the time before")
        await storage.checkIfNeeded()
        #expect(storage.notWritable.count == 1 && log.all.count == 2)
    }

    /// Found out by the take itself, as it begins: it says so.
    @Test func recordedBeforeTheAnswer() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try drives.plug()
        let storage = try await storage()
        let store = try RecordingStore(root: folder.appendingPathComponent("store"))
        drives.refusal = POSIXError(.EROFS)
        drives.hang()
        let check = Task { await storage.checkIfNeeded() }
        try await until { drives.waiting == 1 }
        let now = storage.conditions(regia: .byItself, hasLog: true)
        let rates = FormatRates(nominal: 100, resolution: .uhd4K, fps: 30)
        let taking = Task { await storage.take(.log, now, settings: CameraSettings(), rates: rates, store: store) }
        await Task.yield()
        drives.release()
        await check.value
        // Later than the half second it had, the drive only looked slow.
        let isSlow = storage.busy.isEmpty == false
        #expect(await taking.value.plan.second == nil)
        #expect(storage.takeNotice == .driveNotReady(isSlow ? .busy : .notWritable, then: .regia))
    }

    /// Of access, first: nothing can be tried without.
    @Test func notWithoutPermission() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try drives.plug()
        drives.access = .notAsked
        let storage = try await storage()
        await storage.checkIfNeeded()
        #expect(drives.scoped.started == 0 && log.all.isEmpty)
        await storage.allowDrives()
        await storage.checkIfNeeded()
        #expect(drives.scoped == (1, 1))
    }

    /// The Mac's own answers, on a real read-only file system.
    @Test func aRealReadOnlyExFAT() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = try DiskImage(.exFAT, megabytes: 20, isReadOnly: true)
        try drives.plug(folder: image.folder)
        let storage = try await storage()
        await storage.checkIfNeeded()
        let volume = try #require(storage.notWritable["T7"])
        #expect(volume.isReadOnly == true && volume.format?.uppercased().contains("EXFAT") == true, "\(volume)")
        let causes = try #require(log.all.first).causes
        #expect(causes.isReadOnlyDrive, "\(causes)")
    }
}

@Suite(.serialized, .timeLimit(.minutes(2))) struct TakeFailureTests {
    private func failures(_ stage: Stage) -> [DriveFailure] { DriveFailureLog(folder: stage.root).all }

    /// The first thing asked of it is refused.
    @Test func noFile() async throws {
        let stage = try Stage()
        defer { stage.remove() }
        stage.drives.refusal = POSIXError(.EIO)
        let recorder = try stage.recorder(.standard)
        try await until { !failures(stage).isEmpty }
        _ = await recorder.finish()
        let failure = try #require(failures(stage).first)
        #expect(failures(stage).count == 1 && failure.work == .take && failure.stage == .newFile)
        #expect(failure.causes.map(\.code) == [Int(EIO)] && failure.volume == nil)
        #expect(failure.format == .standard && failure.size == "640x360" && failure.fps == 30)
    }

    /// What a take meets on a drive nobody has checked.
    @Test func aRealReadOnlyExFAT() async throws {
        let image = try DiskImage(.exFAT, megabytes: 20, isReadOnly: true)
        let stage = try Stage()
        defer { stage.remove() }
        try stage.drives.plug(folder: image.folder)
        let recorder = try stage.recorder(.standard)
        try await until { !failures(stage).isEmpty }
        try stage.settle(await recorder.finish())
        let failure = try #require(failures(stage).first)
        #expect(stage.told.stops.map(\.cause) == [.failed] && failure.stage == .start, "\(failure)")
        #expect(failures(stage).count == 1 && !failure.causes.isEmpty && failure.volume?.isReadOnly == true, "\(failure)")
    }

    /// Really full, not only said to be.
    @Test func aRealFullExFAT() async throws {
        let image = try DiskImage(.exFAT, megabytes: 12)
        let stage = try Stage(noise: true)
        defer { stage.remove() }
        try stage.drives.plug(folder: image.folder)
        let recorder = try stage.recorder(.logProRes)
        var next = 0
        while stage.told.stops.isEmpty, next < 3000 {
            try await stage.record(next..<(next + 1), recorder)
            next += 1
        }
        _ = await recorder.finish()
        #expect(stage.told.stops.first?.cause == .full)
        let failure = try #require(failures(stage).first)
        #expect(failures(stage).count == 1 && [.append, .finish].contains(failure.stage), "\(failure)")
        #expect(failure.causes.first?.code == AVError.diskFull.rawValue, "\(failure)")
    }

    /// iOS says 0 for «none»: one file, not one a second, and it is written down.
    @Test(arguments: [0, 4_294_967_295]) func theLargestFile(maximum: Int) async throws {
        let stage = try Stage()
        defer { stage.remove() }
        stage.drives.describe(as: DriveVolume(format: "ExFAT", isReadOnly: false, maximumFileSize: maximum))
        let recorder = try stage.recorder(.log)
        try await stage.record(0..<90, recorder)
        try stage.settle(await recorder.finish())
        #expect(try stage.onDrive().count == 1 && stage.told.stops.isEmpty)
        #expect(failures(stage).map(\.stage) == (maximum == 0 ? [.sizeLimit] : []))
        #expect(failures(stage).allSatisfy { $0.volume?.maximumFileSize == 0 && $0.causes.isEmpty })
    }
}
