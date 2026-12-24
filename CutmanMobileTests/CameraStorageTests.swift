import CutmanAppModel
import CutmanCamera
import Foundation
import Testing

@testable import CutmanMobile

/// A drive made of a folder: it comes, goes and hangs when the test says so.
private final class FolderDrive: DriveProviding, @unchecked Sendable {
    // @unchecked: every `var` is touched only under `lock`.
    static let target = SaveTarget.drive(id: "T7", name: "Samsung T7")
    enum Hang { case opening, closing }

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("drive-\(UUID().uuidString)")
    let isSupported = true
    let access = DriveAccess.granted
    private let lock = NSLock()
    private var isHere: Bool
    private var broken = false
    private var given = 0
    private var gate: (at: Hang, open: DispatchSemaphore)?
    private var listeners: [AsyncStream<Void>.Continuation] = []

    init(isHere: Bool) throws {
        self.isHere = isHere
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// It is in the list and takes no file.
    var isBroken: Bool { get { lock.withLock { broken } } set { lock.withLock { broken = newValue } } }
    /// Without those of the speed test.
    var movies: Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).count { $0.hasSuffix(".MOV") }
    }

    func plug(_ isHere: Bool) {
        lock.withLock { self.isHere = isHere }
        lock.withLock { listeners }.forEach { $0.yield() }
    }

    func hang(at what: Hang) { lock.withLock { gate = (what, DispatchSemaphore(value: 0)) } }
    func release() {
        lock.withLock {
            defer { gate = nil }
            return gate
        }?.open.signal()
    }
    private func wait(_ here: Hang) {
        guard let gate = lock.withLock({ gate }), gate.at == here else { return }
        gate.open.wait()
        gate.open.signal()
    }

    func requestAccess() async -> Bool { true }
    var drives: [ExternalDrive] {
        lock.withLock { isHere }
            ? [ExternalDrive(id: "T7", name: "Samsung T7", freeBytes: 900_000_000_000, isRecommended: true)] : []
    }
    func changes() -> AsyncStream<Void> { AsyncStream { stream in lock.withLock { listeners.append(stream) } } }
    func newFile(on id: String, extension: String) throws -> ScopedFile {
        wait(.opening)
        guard drive(id) != nil else { throw DriveError.missing }
        guard !isBroken else { throw DriveError.noFile }
        let number = lock.withLock {
            given += 1
            return given
        }
        return ScopedFile(
            folder.appendingPathComponent(String(format: "IMG_%04d.\(`extension`)", number)), start: { _ in true },
            stop: { _ in self.wait(.closing) })
    }
}

/// «Salva» and «Dove salvare» through the whole app but the sensor: the files
/// are real, the gallery and the drive are false.
@MainActor
@Suite("Camera storage", .serialized)
struct CameraStorageTests {
    enum Place: String, CaseIterable, Sendable {
        case gallery, regiaOnly, drive, driveMissing
        var target: SaveTarget {
            switch self {
            case .gallery: .gallery
            case .regiaOnly: .noCopy
            case .drive, .driveMissing: FolderDrive.target
            }
        }
    }

    /// One row of the table: what the operator chose, the files there must be
    /// («where: format»), and what is said before recording.
    struct Row: Sendable, CustomTestStringConvertible {
        var isSending: Bool
        var format: SaveFormat
        var place: Place
        var files: Set<String>
        var said: String?
        var testDescription: String { "\(isSending ? "on" : "off"), \(format.name), \(place.rawValue)" }

        init(_ isSending: Bool, _ format: SaveFormat, _ place: Place, _ files: Set<String>, _ said: String? = nil) {
            (self.isSending, self.format, self.place, self.files, self.said) = (isSending, format, place, files, said)
        }
    }

    nonisolated static let table: [Row] = [
        // «Invio automatico» on: the regia always gets the Standard.
        Row(true, .standard, .gallery, ["regia: Standard", "gallery: Standard"]),
        Row(true, .log, .gallery, ["regia: Standard", "gallery: Log"]),
        Row(true, .logProRes, .gallery, ["regia: Standard", "gallery: Log"], "Log ProRes non disponibile"),
        Row(true, .standard, .regiaOnly, ["regia: Standard"]),
        Row(true, .log, .regiaOnly, ["regia: Standard", "gallery: Log"], "Il video resta in galleria"),
        Row(true, .logProRes, .regiaOnly, ["regia: Standard", "gallery: Log"], "Log ProRes non disponibile"),
        Row(true, .standard, .drive, ["regia: Standard", "drive: Standard"]),
        Row(true, .log, .drive, ["regia: Standard", "drive: Log"]),
        Row(true, .logProRes, .drive, ["regia: Standard", "drive: Log ProRes"]),
        Row(true, .standard, .driveMissing, ["regia: Standard"], "Chiavetta non collegata"),
        Row(true, .log, .driveMissing, ["regia: Standard"], "Chiavetta non collegata"),
        Row(true, .logProRes, .driveMissing, ["regia: Standard"], "Chiavetta non collegata"),
        // Off: the operator's file only, and never nowhere.
        Row(false, .standard, .gallery, ["gallery: Standard"]),
        Row(false, .log, .gallery, ["gallery: Log"]),
        Row(false, .logProRes, .gallery, ["gallery: Log"], "Log ProRes non disponibile"),
        Row(false, .standard, .regiaOnly, ["gallery: Standard"]),
        Row(false, .log, .regiaOnly, ["gallery: Log"], "Il video resta in galleria"),
        Row(false, .logProRes, .regiaOnly, ["gallery: Log"], "Log ProRes non disponibile"),
        Row(false, .standard, .drive, ["drive: Standard"]),
        Row(false, .log, .drive, ["drive: Log"]),
        Row(false, .logProRes, .drive, ["drive: Log ProRes"]),
        Row(false, .standard, .driveMissing, ["gallery: Standard"], "Chiavetta non collegata"),
        Row(false, .log, .driveMissing, ["gallery: Log"], "Chiavetta non collegata"),
        Row(false, .logProRes, .driveMissing, ["gallery: Log"], "Chiavetta non collegata"),
    ]

    private final class Gallery: @unchecked Sendable {
        // @unchecked: every `var` is touched only under `lock`.
        private let lock = NSLock()
        private var asked: [UUID] = []
        private var works = true
        var copies: [UUID] { lock.withLock { asked } }
        var canCopy: Bool { get { lock.withLock { works } } set { lock.withLock { works = newValue } } }
        func copy(_ id: UUID) -> Bool {
            lock.withLock {
                asked.append(id)
                return works
            }
        }
    }

    private struct Rig {
        let host: CameraHost
        let model: AppModel
        let store: RecordingStore
        let gallery: Gallery
        let drive: FolderDrive
        @MainActor var controller: CameraController { get throws { try #require(host.controller) } }

        /// The files there are, as in the table; one that is nowhere the
        /// operator can reach is «app: …».
        @MainActor
        func files() -> [String] {
            let queued = Set(model.items.map(\.recordingID))
            return store.everything.flatMap { item in
                var places: [String] = []
                if item.kind.drive != nil { places.append("drive") }
                if queued.contains(item.recordingID) { places.append("regia") }
                if gallery.copies.contains(item.id) { places.append("gallery") }
                return (places.isEmpty ? ["app"] : places).map { "\($0): \(item.kind.format.name)" }
            }
        }
    }

    /// The camera open, with these choices.
    private func opened(
        sending: Bool, _ format: SaveFormat, _ target: SaveTarget, hasDrive: Bool = true, messageSeconds: Double = 0.3
    ) async throws -> Rig {
        let store = try RecordingStore(
            root: FileManager.default.temporaryDirectory.appendingPathComponent("storage-\(UUID().uuidString)"))
        let model = (sending ? Fixture.cameraReady : .cameraNotSending).makeModel(camera: CameraArchive(store: store))
        let gallery = Gallery()
        let drive = try FolderDrive(isHere: hasDrive)
        let host = CameraHost(
            model: model,
            parts: CameraParts(
                makeDriver: { FixtureCamera(hasLog: true, now: { Date() }) }, store: store, drives: drive,
                saveCopy: { gallery.copy($0) },
                permissions: CameraPermissions(answer: { _ in .granted }, ask: { _ in }),
                memory: InMemoryKeyValueStore(), freeSpace: { 200_000_000_000 },
                battery: { BatteryReading(percent: 80, isCharging: false) }, messageSeconds: messageSeconds))
        let rig = Rig(host: host, model: model, store: store, gallery: gallery, drive: drive)
        host.scene(isActive: true, isBackground: false)
        await host.settled()
        let controller = try rig.controller
        if hasDrive { try await until("the drive is there") { !controller.storage.drives.isEmpty } }
        await host.change { $0.saveFormat = format }
        controller.setTarget(target)
        return rig
    }

    private func until(_ what: Comment, _ condition: () -> Bool) async throws {
        for _ in 0..<400 where !condition() { try await Task.sleep(for: .milliseconds(25)) }
        try #require(condition(), what)
    }

    @Test("which files, where", arguments: table)
    func files(of row: Row) async throws {
        let rig = try await opened(
            sending: row.isSending, row.format, row.place.target, hasDrive: row.place != .driveMissing)
        #expect(rig.host.beforeTakeNotice?.title == row.said)
        // The simulator has no ProRes encoder: for these two rows the plan,
        // `LogTakeTests.proResOnTheDrive` writes the files.
        guard !row.files.contains("drive: Log ProRes") else {
            let plan = try rig.controller.nextPlan
            #expect(plan.second == .init(format: .logProRes, place: .drive(id: "T7", name: "Samsung T7")))
            #expect(plan.main == (row.isSending ? .init(galleryCopy: false) : nil))
            return
        }
        await rig.host.record()
        #expect(try rig.controller.state == .recording)
        await rig.host.toggleRecording()
        await rig.host.copied()
        #expect(rig.files().sorted() == row.files.sorted())
        #expect(rig.drive.movies == row.files.count { $0.hasPrefix("drive") })
        #expect(rig.store.everything.allSatisfy { $0.state == .finished })
        #expect(CameraArchive(store: rig.store).toSend().allSatisfy { !$0.originalName.contains("LOG") })
    }

    @Test("«Invio automatico» flipped during a take: its files are those of the start; the next take follows the switch")
    func flippedMeanwhile() async throws {
        let rig = try await opened(sending: true, .log, FolderDrive.target)
        await rig.host.record()
        await rig.model.setAutoSend(false)
        await rig.host.toggleRecording()
        #expect(rig.files().sorted() == ["drive: Log", "regia: Standard"])
        await rig.host.record()
        await rig.model.setAutoSend(true)
        await rig.host.toggleRecording()
        await rig.host.copied()
        #expect(rig.files().sorted() == ["drive: Log", "drive: Log", "regia: Standard"])
    }

    @Test("flipped between the tap and the first file: what `cameraStarts` wrote down holds")
    func flippedAtTheTap() async {
        let model = Fixture.cameraReady.makeModel()
        model.isCameraRecording = true
        model.cameraStarts(at: Date())
        await model.setAutoSend(false)
        #expect(model.sendsThisTake && !model.sendsCameraVideos)
        model.isCameraRecording = false
        #expect(!model.sendsThisTake)
    }

    // MARK: - On the screen

    @Test("the only file waits for the drive: said, and nothing looks like a recording")
    func opening() async throws {
        let rig = try await opened(sending: false, .log, FolderDrive.target)
        rig.drive.hang(at: .opening)
        let tap = Task { await rig.host.record() }
        try await until("said") { rig.host.notice?.title == "Sto aprendo la chiavetta" }
        #expect(!rig.host.isRecording)
        rig.drive.release()
        await tap.value
        #expect(rig.host.isRecording && rig.host.notice == nil)
        await rig.host.toggleRecording()
        try await until("said") { rig.host.message?.title == "Video salvato" }
        #expect(rig.host.message?.detail?.hasSuffix("sulla chiavetta") == true)
    }

    @Test("the drive does not open: the reason, not «Il file non si è aperto»")
    func doesNotOpen() async throws {
        let rig = try await opened(sending: false, .log, FolderDrive.target)
        rig.drive.isBroken = true
        await rig.host.record()
        #expect(rig.host.notice?.title == "La chiavetta non si apre")
        rig.drive.isBroken = false
        await rig.host.record()
        #expect(rig.host.isRecording && rig.host.notice == nil)
        await rig.host.toggleRecording()
    }

    @Test("the drive still writes after the stop: «non staccarla» until it is over, then «la puoi staccare»")
    func stillWriting() async throws {
        let rig = try await opened(sending: true, .log, FolderDrive.target)
        await rig.host.record()
        rig.drive.hang(at: .closing)
        await rig.host.toggleRecording()
        try await until("said") { rig.host.message?.title.hasPrefix("Video salvato, in") == true }
        #expect(rig.host.message?.detail == "La chiavetta sta ancora scrivendo: non staccarla.")
        try await until("it stays") { rig.host.message == nil }
        #expect(rig.host.notice?.title == "La chiavetta sta ancora scrivendo")
        #expect(rig.files().contains("regia: Standard"), "the regia does not wait for the drive")
        rig.drive.release()
        try await until("over") { rig.host.message == CameraWords.driveIsFree }
        #expect(rig.host.closingNotice == nil)
    }

    @Test("pulled out while recording, with a clean screen: the controls come back and say it")
    func pulled() async throws {
        let rig = try await opened(sending: true, .log, FolderDrive.target)
        await rig.host.record()
        rig.host.hideControls()
        #expect(rig.host.isClean)
        rig.drive.plug(false)
        try await until("said") { rig.host.message?.title == "Chiavetta scollegata" }
        #expect(!rig.host.isClean && rig.host.isRecording)
        await rig.host.toggleRecording()
        #expect(rig.files().contains("regia: Standard"))
    }

    @Test("the Log was not copied: only in the app, never «parte lo stesso per la regia»; tried again")
    func logNotCopied() async throws {
        let rig = try await opened(sending: true, .log, .gallery, messageSeconds: 60)
        rig.gallery.canCopy = false
        await rig.host.record()
        await rig.host.toggleRecording()
        await rig.host.copied()
        try await until("said") { rig.host.message?.title == "Il Log è solo nell'app" }
        #expect(rig.host.onlyInApp == 1 && rig.host.leftOutMovies.map(\.kind.format) == [.log])
    }

    // MARK: - After a crash

    @Test("at launch the recording of the regia is the one named; a file lost on a drive is named too")
    func afterCrash() throws {
        let store = try RecordingStore(
            root: FileManager.default.temporaryDirectory.appendingPathComponent("storage-\(UUID().uuidString)"))
        let model = Fixture.cameraReady.makeModel()
        let take = UUID()
        let regia = try store.begin(at: Date(), galleryCopy: false, kind: RecordingKind(take: take))
        var kind = RecordingKind(format: .log, isForRegia: false, take: take)
        let log = try store.begin(at: Date(), galleryCopy: true, kind: kind)
        kind.drive = DriveFile(driveName: "Samsung T7", fileName: "IMG_0007.MOV")
        let lost = try store.begin(at: Date(), galleryCopy: false, kind: kind)
        #expect(CameraWords.afterCrash([], lostOnDrive: [], model) == nil)
        #expect(CameraWords.afterCrash([regia, log], lostOnDrive: [], model)?.contains(regia.originalName) == true)
        let text = try #require(CameraWords.afterCrash([log], lostOnDrive: [lost], model))
        #expect(text.contains(log.originalName) && text.hasSuffix("Interrotto sulla chiavetta Samsung T7: IMG_0007.MOV."))
    }

    // MARK: - Never queued

    @Test("the gallery copy of a Log picked by hand: refused; with the Standard of the same take, that one")
    func pickedLog() throws {
        let store = try RecordingStore(
            root: FileManager.default.temporaryDirectory.appendingPathComponent("storage-\(UUID().uuidString)"))
        let archive = CameraArchive(store: store)
        let videos = PhotoVideoSource(camera: archive)
        func add(_ kind: RecordingKind, copy: String? = nil) throws -> StoredRecording {
            let item = try store.begin(at: Date(), galleryCopy: copy != nil, kind: kind)
            try Data([1]).write(to: store.movieURL(item.id))
            try store.finish(item.id)
            if let copy { try store.setGallery(item.id, .started(localIdentifier: copy)) }
            return item
        }
        _ = try add(RecordingKind(format: .log, isForRegia: false, take: UUID()), copy: "alone")
        #expect(videos.transfer(forLocalIdentifier: "alone", automatic: false) == nil)
        #expect(videos.isOriginal(localIdentifier: "alone") && archive.toSend().isEmpty)
        let take = UUID()
        _ = try add(RecordingKind(format: .log, isForRegia: false, take: take), copy: "log")
        let standard = try add(RecordingKind(take: take))
        #expect(videos.transfer(forLocalIdentifier: "log", automatic: false)?.recordingID == standard.recordingID)
        #expect(!videos.isOriginal(localIdentifier: "log") && !videos.isOriginal(localIdentifier: "stranger"))
    }

    @Test("a copy of a Log that was cut is finished at the next launch, like any other")
    func finishesTheLog() async throws {
        var archive = CameraArchive(
            store: try RecordingStore(
                root: FileManager.default.temporaryDirectory.appendingPathComponent("storage-\(UUID().uuidString)")))
        archive.addToGallery = { _, _, _, _ in "G1" }
        archive.isInGallery = { _ in true }
        let store = archive.store
        let item = try store.begin(
            at: Date(), galleryCopy: true, kind: RecordingKind(format: .log, isForRegia: false, take: UUID()))
        try Data([1]).write(to: store.movieURL(item.id))
        try store.finish(item.id)
        await archive.finishCopies()
        #expect(store.recording(item.id)?.gallery == .saved(localIdentifier: "G1"))
        #expect(!store.hasMovie(item.id), "the gallery has it, and nobody else waits for it")
    }
}
