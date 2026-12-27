import CutmanAppModel
import CutmanCamera
import CutmanLibrary
import CutmanTransfer
import Foundation
import Testing

@testable import CutmanMobile

/// «Formato» and «File» through the whole app but the sensor: the files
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
            case .drive, .driveMissing: FixtureDrive.target
            }
        }
    }

    /// One row of the table: what the operator chose, the files there must be
    /// («where: format»), and what is said before recording.
    struct Row: Sendable, CustomTestStringConvertible {
        var regia: RegiaUse
        var format: SaveFormat
        var place: Place
        var files: Set<String>
        var said: String?
        var testDescription: String { "\(regia), \(format.name), \(place.rawValue)" }

        init(_ regia: RegiaUse, _ format: SaveFormat, _ place: Place, _ files: Set<String>, _ said: String? = nil) {
            (self.regia, self.format, self.place, self.files, self.said) = (regia, format, place, files, said)
        }
    }

    nonisolated static let table: [Row] = [
        // «Invio automatico» on.
        Row(.byItself, .standard, .gallery, ["regia: Standard", "gallery: Standard"]),
        Row(.byItself, .log, .gallery, ["regia: Standard", "gallery: Log"]),
        Row(.byItself, .logProRes, .gallery, ["regia: Standard", "gallery: Log"], "Log ProRes non disponibile"),
        Row(.byItself, .standard, .regiaOnly, ["regia: Standard"]),
        Row(.byItself, .log, .regiaOnly, ["regia: Standard", "gallery: Log"], "Il video resta in galleria"),
        Row(.byItself, .logProRes, .regiaOnly, ["regia: Standard", "gallery: Log"], "Log ProRes non disponibile"),
        Row(.byItself, .standard, .drive, ["regia: Standard", "drive: Standard"]),
        Row(.byItself, .log, .drive, ["regia: Standard", "drive: Log"]),
        Row(.byItself, .logProRes, .drive, ["regia: Standard", "drive: Log ProRes"]),
        Row(.byItself, .standard, .driveMissing, ["regia: Standard"], "Supporto non collegato"),
        Row(.byItself, .log, .driveMissing, ["regia: Standard"], "Supporto non collegato"),
        Row(.byItself, .logProRes, .driveMissing, ["regia: Standard"], "Supporto non collegato"),
        // Off: the same files, and the Standard waits in the gallery.
        Row(.byHand, .standard, .gallery, ["gallery: Standard"]),
        Row(.byHand, .log, .gallery, ["gallery: Standard", "gallery: Log"]),
        Row(.byHand, .logProRes, .gallery, ["gallery: Standard", "gallery: Log"], "Log ProRes non disponibile"),
        Row(.byHand, .standard, .regiaOnly, ["gallery: Standard"]),
        Row(.byHand, .log, .regiaOnly, ["gallery: Standard", "gallery: Log"], "Il video resta in galleria"),
        Row(.byHand, .logProRes, .regiaOnly, ["gallery: Standard", "gallery: Log"], "Log ProRes non disponibile"),
        Row(.byHand, .standard, .drive, ["gallery: Standard", "drive: Standard"]),
        Row(.byHand, .log, .drive, ["gallery: Standard", "drive: Log"]),
        Row(.byHand, .logProRes, .drive, ["gallery: Standard", "drive: Log ProRes"]),
        Row(.byHand, .standard, .driveMissing, ["gallery: Standard"], "Supporto non collegato"),
        Row(.byHand, .log, .driveMissing, ["gallery: Standard"], "Supporto non collegato"),
        Row(.byHand, .logProRes, .driveMissing, ["gallery: Standard"], "Supporto non collegato"),
        // The regia not in use: the operator's file only, and never nowhere.
        Row(.notInUse, .standard, .gallery, ["gallery: Standard"]),
        Row(.notInUse, .log, .gallery, ["gallery: Log"]),
        Row(.notInUse, .logProRes, .gallery, ["gallery: Log"], "Log ProRes non disponibile"),
        Row(.notInUse, .standard, .regiaOnly, ["gallery: Standard"]),
        Row(.notInUse, .log, .regiaOnly, ["gallery: Log"], "Il video resta in galleria"),
        Row(.notInUse, .logProRes, .regiaOnly, ["gallery: Log"], "Log ProRes non disponibile"),
        Row(.notInUse, .standard, .drive, ["drive: Standard"]),
        Row(.notInUse, .log, .drive, ["drive: Log"]),
        Row(.notInUse, .logProRes, .drive, ["drive: Log ProRes"]),
        Row(.notInUse, .standard, .driveMissing, ["gallery: Standard"], "Supporto non collegato"),
        Row(.notInUse, .log, .driveMissing, ["gallery: Log"], "Supporto non collegato"),
        Row(.notInUse, .logProRes, .driveMissing, ["gallery: Log"], "Supporto non collegato"),
    ]

    private final class Gallery: @unchecked Sendable {
        // @unchecked: every `var` is touched only under `lock`.
        private let lock = NSLock()
        private var saved: Set<UUID> = []
        private var refuses = false
        var copies: Set<UUID> { lock.withLock { saved } }
        var refusesLogs: Bool { get { lock.withLock { refuses } } set { lock.withLock { refuses = newValue } } }

        func archive(_ store: RecordingStore) -> CameraArchive {
            var archive = CameraArchive(store: store)
            archive.addToGallery = { url, name, _, _ in
                try self.lock.withLock {
                    if self.refuses, name.contains("LOG") { throw CocoaError(.fileWriteUnknown) }
                    let id = url.deletingPathExtension().lastPathComponent
                    self.saved.insert(try #require(UUID(uuidString: id)))
                    return "G-" + id
                }
            }
            archive.isInGallery = { _ in true }
            return archive
        }
    }

    private struct Rig {
        let host: CameraHost
        let model: AppModel
        let store: RecordingStore
        let gallery: Gallery
        let drive: FixtureDrive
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
        _ regia: RegiaUse, _ format: SaveFormat, _ target: SaveTarget, hasDrive: Bool = true, messageSeconds: Double = 0.3
    ) async throws -> Rig {
        let store = try RecordingStore(
            root: FileManager.default.temporaryDirectory.appendingPathComponent("storage-\(UUID().uuidString)"))
        let gallery = Gallery()
        let archive = gallery.archive(store)
        let model = (regia == .byHand ? Fixture.cameraNotSending : .cameraReady).makeModel(camera: archive)
        if regia == .notInUse { await model.setUsesRegia(false) }
        let drive = try FixtureDrive(isHere: hasDrive)
        let host = CameraHost(
            model: model,
            parts: CameraParts(
                makeDriver: { FixtureCamera(hasLog: true, now: { Date() }) }, store: store, drives: drive,
                saveCopy: { await archive.saveCopy($0) },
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
        // Not at some beat of the test, which may want the drive to hang.
        await controller.storage.checkIfNeeded()
        return rig
    }

    private func until(_ what: Comment, _ condition: () -> Bool) async throws {
        for _ in 0..<400 where !condition() { try await Task.sleep(for: .milliseconds(25)) }
        try #require(condition(), what)
    }

    @Test("which files, where", arguments: table)
    func files(of row: Row) async throws {
        let rig = try await opened(
            row.regia, row.format, row.place.target, hasDrive: row.place != .driveMissing)
        #expect(rig.host.beforeTakeNotice?.title == row.said)
        if let said = row.said { #expect(rig.host.notice?.title == said, "over the picture") }
        // The simulator has no ProRes encoder: for these two rows the plan,
        // `LogTakeTests.proResOnTheDrive` writes the files.
        guard !row.files.contains("drive: Log ProRes") else {
            let plan = try rig.controller.nextPlan
            #expect(plan.second == .init(format: .logProRes, place: .drive(id: "T7", name: "Samsung T7")))
            #expect(plan.main == (row.regia == .notInUse ? nil : .init(galleryCopy: row.regia == .byHand)))
            return
        }
        await rig.host.record()
        #expect(try rig.controller.state == .recording)
        await rig.host.toggleRecording()
        await rig.host.copied()
        #expect(rig.files().sorted() == row.files.sorted())
        #expect(rig.drive.movies == row.files.count { $0.hasPrefix("drive") })
        // The stop does not wait for a drive that takes its time to close a file.
        try await until("every file is closed") { rig.store.everything.allSatisfy { $0.state == .finished } }
        #expect(CameraArchive(store: rig.store).toSend().allSatisfy { !$0.originalName.contains("LOG") })
        // Once the gallery has it, the app keeps only what waits to be sent.
        let queued = Set(rig.model.items.map(\.recordingID))
        for item in rig.store.everything where item.kind.drive == nil {
            #expect(rig.store.hasMovie(item.id) == queued.contains(item.recordingID), "\(item.originalName)")
        }
    }

    @Test("a custom format: its file for the operator, the Standard for the regia", arguments: [
        (CodecFamily.hevc, VideoColour.hdr, "HEVC HDR"), (.hevc, .rec709, "HEVC"), (.h264, .rec709, "H.264"),
    ])
    func custom(_ codec: CodecFamily, _ colour: VideoColour, _ name: String) async throws {
        let rig = try await opened(.byItself, .custom, .gallery)
        await rig.host.change {
            $0.custom.codec = codec
            $0.custom.colour = colour
        }
        #expect(rig.host.beforeTakeNotice == nil)
        await rig.host.record()
        await rig.host.toggleRecording()
        await rig.host.copied()
        #expect(rig.files().sorted() == ["gallery: \(name)", "regia: Standard"])
        // The stop does not wait for a drive that takes its time to close a file.
        try await until("every file is closed") { rig.store.everything.allSatisfy { $0.state == .finished } }
    }

    @Test("flipped during a take: its files are those of the start; the next take follows the switches")
    func flippedMeanwhile() async throws {
        let rig = try await opened(.byItself, .log, FixtureDrive.target)
        await rig.host.record()
        await rig.model.setAutoSend(false)
        await rig.host.toggleRecording()
        #expect(rig.files().sorted() == ["drive: Log", "regia: Standard"])
        await rig.host.record()
        await rig.model.setAutoSend(true)
        await rig.host.toggleRecording()
        await rig.host.copied()
        #expect(rig.files().sorted() == ["drive: Log", "drive: Log", "gallery: Standard", "regia: Standard"])
        // The regia is turned off: its Standard is there already.
        await rig.host.record()
        await rig.model.setUsesRegia(false)
        await rig.host.toggleRecording()
        await rig.host.copied()
        #expect(rig.files().count { $0 == "gallery: Standard" } == 2 && rig.files().count { $0 == "drive: Log" } == 3)
        await rig.host.record()
        await rig.host.toggleRecording()
        await rig.host.copied()
        #expect(rig.files().count { $0.hasSuffix("Standard") } == 3 && rig.files().count { $0 == "drive: Log" } == 4)
    }

    @Test("flipped between the tap and the first file: what `cameraStarts` wrote down holds")
    func flippedAtTheTap() async {
        let model = Fixture.cameraReady.makeModel()
        #expect(model.regiaUse == .byItself)
        model.isCameraRecording = true
        model.cameraStarts(at: Date())
        await model.setAutoSend(false)
        #expect(model.regiaUse == .byItself)
        model.isCameraRecording = false
        #expect(model.regiaUse == .byHand)
        model.isCameraRecording = true
        model.cameraStarts(at: Date())
        await model.setUsesRegia(false)
        #expect(model.regiaUse == .byHand)
        model.isCameraRecording = false
        #expect(model.regiaUse == .notInUse)
    }

    // MARK: - On the screen

    @Test("the only file waits for the drive: said, and nothing looks like a recording")
    func opening() async throws {
        let rig = try await opened(.notInUse, .log, FixtureDrive.target)
        rig.drive.hang(at: .opening)
        let tap = Task { await rig.host.record() }
        try await until("said") { rig.host.notice?.title == "Sto aprendo il supporto" }
        #expect(!rig.host.isRecording)
        rig.drive.release(.opening)
        await tap.value
        #expect(rig.host.isRecording && rig.host.notice == nil)
        await rig.host.toggleRecording()
        try await until("said") { rig.host.message?.title == "Video salvato" }
        #expect(rig.host.message?.detail?.hasSuffix("sul supporto") == true)
    }

    @Test("the iPhone cannot write on it: said before, and the take goes where it does without the drive")
    func notWritable() async throws {
        let rig = try await opened(.byItself, .log, .gallery)
        rig.drive.isReadOnly = true
        rig.host.save(to: FixtureDrive.target)
        let controller = try rig.controller
        try await until("found out by itself") { !controller.storage.notWritable.isEmpty }
        #expect(rig.host.notice?.title == "L'iPhone non può scrivere su questo supporto")
        #expect(rig.host.notice?.detail == "Il video va solo in regia, in Standard.")
        #expect(TakeSigns(controller, isRoomy: true).drive?.text == "Non scrivibile")
        #expect(CameraWords.place(controller) == "Samsung T7, non scrivibile")
        await rig.host.record()
        #expect(rig.host.isRecording && TakeSigns(controller, isRoomy: true).drive?.text == "Non scrivibile")
        await rig.host.toggleRecording()
        await rig.host.copied()
        #expect(rig.files() == ["regia: Standard"] && rig.drive.movies == 0)
        // Another in its place, or the same one formatted.
        rig.drive.plug(false)
        try await until("out") { controller.storage.drive == nil }
        rig.drive.isReadOnly = false
        rig.drive.plug(true)
        try await until("in") { controller.storage.drive != nil }
        await controller.storage.checkIfNeeded()
        #expect(rig.host.beforeTakeNotice == nil && CameraWords.place(controller) == "Samsung T7")
    }

    @Test("the drive does not open: the reason, not «Il file non si è aperto»")
    func doesNotOpen() async throws {
        let rig = try await opened(.notInUse, .log, FixtureDrive.target)
        rig.drive.isBroken = true
        await rig.host.record()
        #expect(rig.host.notice?.title == "Il supporto non si apre")
        // The top bar too, instead of the time left there.
        let controller = try rig.controller
        func signs() -> TakeSigns { TakeSigns(controller, isRoomy: true) }
        #expect(signs().drive == .init(text: "Non si apre", spoken: "Supporto: non si apre", isTrouble: true))
        #expect(signs().minutes == nil, "they are the drive's")
        rig.host.save(to: .gallery)
        #expect(signs().drive == nil)
        rig.host.save(to: FixtureDrive.target)
        #expect(signs().drive?.text == "Non si apre")
        // Plugged in again.
        rig.drive.plug(false)
        try await until("out") { signs().drive?.text == "Scollegato" }
        rig.drive.plug(true)
        try await until("in") { signs().drive?.isTrouble == false }
        await rig.host.record()
        #expect(signs().drive?.text == "Non si apre")
        rig.drive.isBroken = false
        await rig.host.record()
        #expect(rig.host.isRecording && signs().drive?.isTrouble == false)
        #expect(rig.host.notice == nil)
        await rig.host.toggleRecording()
        #expect(signs().drive?.isTrouble == false)
    }

    @Test("«Registra» again at once after a drive that did not open: why it did not, known later, is of no file")
    func againAtOnce() async throws {
        let rig = try await opened(.notInUse, .log, FixtureDrive.target)
        rig.drive.isBroken = true
        await rig.host.record()
        rig.drive.isBroken = false
        await rig.host.record()
        #expect(rig.host.isRecording)
        // It is asked of the drive for a second.
        for _ in 0..<60 {
            try await Task.sleep(for: .milliseconds(25))
            #expect(rig.host.notice == nil && rig.host.waitingNotices.isEmpty)
            if rig.host.notice != nil { break }
        }
        #expect(!isFreeSaid(rig))
        await rig.host.toggleRecording()
        try await until("saved") { rig.host.message?.title == "Video salvato" }
    }

    @Test("the drive still writes after the stop: «non staccarlo» until it is over, then «lo puoi staccare»")
    func stillWriting() async throws {
        let rig = try await opened(.byItself, .log, FixtureDrive.target)
        await rig.host.record()
        rig.drive.hang(at: .closing)
        await rig.host.toggleRecording()
        try await until("said") { rig.host.message?.title.hasPrefix("Video salvato, in") == true }
        #expect(rig.host.notice?.title == rig.host.message?.title && rig.host.notice?.tone == .warning)
        #expect(rig.host.notice?.detail?.hasSuffix(CameraWords.doNotUnplug) == true)
        try await until("it stays") { rig.host.message == nil }
        #expect(rig.host.notice?.title == "Il supporto sta ancora scrivendo")
        #expect(rig.files().contains("regia: Standard"), "the regia does not wait for the drive")
        rig.drive.release(.closing)
        try await until("over") { rig.host.message == CameraWords.drive(.savedAndFree) }
        #expect(rig.host.closingNotice == nil)
    }

    /// The first take, whose file is still being closed after the stop.
    private func closingTheFirst(_ regia: RegiaUse) async throws -> Rig {
        let rig = try await opened(regia, .log, FixtureDrive.target, messageSeconds: 1)
        await rig.host.record()
        rig.drive.hang(at: .closing)
        await rig.host.toggleRecording()
        #expect(rig.host.closingNotice != nil)
        return rig
    }

    private func isFreeSaid(_ rig: Rig) -> Bool {
        ([rig.host.message].compactMap(\.self) + rig.host.waitingNotices).contains(CameraWords.drive(.savedAndFree))
    }

    @Test(
        "«lo puoi staccare» waits for the next take that opens its file or writes there, then is said once",
        arguments: [false, true])
    func notFreeYet(_ opensSlowly: Bool) async throws {
        let rig = try await closingTheFirst(.notInUse)
        if opensSlowly { rig.drive.hang(at: .opening) }
        let tap = Task { await rig.host.record() }
        try await until("the next") {
            opensSlowly ? rig.host.notice?.title == "Sto aprendo il supporto" : rig.host.isRecording
        }
        rig.drive.release(.closing)
        try await until("closed") { rig.host.closingNotice == nil }
        try await Task.sleep(for: .milliseconds(200))
        #expect(!isFreeSaid(rig))
        rig.drive.release(.opening)
        await tap.value
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.host.isRecording && !isFreeSaid(rig))
        await rig.host.toggleRecording()
        try await until("free") { rig.host.message == CameraWords.drive(.savedAndFree) }
        try await until("read") { rig.host.message == nil }
        try await Task.sleep(for: .milliseconds(200))
        #expect(!isFreeSaid(rig), "once")
    }

    @Test("the next take does not open: «lo puoi staccare» is with the reason, and goes with it")
    func freeAfterAStartThatFailed() async throws {
        let rig = try await closingTheFirst(.notInUse)
        rig.drive.isBroken = true
        await rig.host.record()
        #expect(rig.host.notice?.title == "Il supporto non si apre")
        #expect(rig.host.notice?.detail?.hasSuffix(CameraWords.doNotUnplug) == true, "the first is still being closed")
        rig.drive.release(.closing)
        try await until("free") { rig.host.notice?.detail?.hasSuffix("Il supporto lo puoi staccare.") == true }
        #expect(rig.host.notice?.title == "Il supporto non si apre")
        rig.drive.isBroken = false
        await rig.host.record()
        #expect(rig.host.isRecording && rig.host.notice?.detail?.contains("staccare") != true)
        #expect(!isFreeSaid(rig), "said already")
        await rig.host.toggleRecording()
    }

    @Test("closing on the SSD, then a take on the phone, then one on the SSD: free only after the last")
    func aTakeOnThePhoneBetween() async throws {
        let rig = try await closingTheFirst(.notInUse)
        let controller = try rig.controller
        rig.host.save(to: .gallery)
        await rig.host.record()
        await rig.host.toggleRecording()
        rig.host.save(to: FixtureDrive.target)
        rig.drive.hang(at: .opening)
        let tap = Task { await rig.host.record() }
        try await until("starting") { rig.host.isStarting }
        rig.drive.release(.closing)
        try await until("closed") { controller.storage.closingNotice == nil }
        try await Task.sleep(for: .milliseconds(200))
        #expect(!isFreeSaid(rig))
        rig.drive.release(.opening)
        await tap.value
        #expect(rig.host.isRecording && !isFreeSaid(rig))
        await rig.host.toggleRecording()
        try await until("free") { rig.host.message == CameraWords.drive(.savedAndFree) }
    }

    @Test("closing on the SSD: nothing on the screen leaves out that it must stay there")
    func doNotUnplugEverywhere() async throws {
        let rig = try await opened(.byItself, .log, FixtureDrive.target, messageSeconds: 1)
        await rig.host.record()
        rig.drive.hang(at: .closing)
        try #require(rig.host.driver as? FixtureCamera).happen(.interrupted(.phoneCall))
        try await until("the card") { rig.host.cut != nil }
        #expect(rig.host.cutText(try #require(rig.host.cut)).hasSuffix(CameraWords.doNotUnplug))
        #expect(rig.host.lastingNotice?.title == "Il supporto sta ancora scrivendo", "over a sheet and the picture alone")
        rig.host.dismissCut()
        rig.host.show(CameraNotice(tone: .good, title: "Preset salvato"))
        #expect(rig.host.notice == CameraNotice(tone: .warning, title: "Preset salvato", detail: CameraWords.doNotUnplug))
        // The scanner takes the camera.
        rig.model.openScanner()
        try await until("closed") { !rig.host.isOpen }
        #expect(rig.host.closingNotice != nil && rig.host.lastingNotice == rig.host.closingNotice)
        rig.drive.release(.closing)
        try await until("over") { rig.host.closingNotice == nil }
        #expect(rig.host.lastingNotice == nil)
    }

    /// What becomes of the only file of a take, on the SSD.
    enum End: String, CaseIterable, Sendable { case whole, closing, full, unplugged }

    @Test("the card of a cut take whose only file is on the SSD: what is true of that file", arguments: End.allCases)
    func cutOnlyOnTheDrive(_ end: End) async throws {
        let rig = try await opened(.notInUse, .log, FixtureDrive.target)
        let camera = try #require(rig.host.driver as? FixtureCamera)
        await rig.host.record()
        camera.write(until: 80)
        let storage = try rig.controller.storage
        func text() -> String { rig.host.cut.map(rig.host.cutText) ?? "" }
        switch end {
        case .whole, .closing:
            if end == .closing { rig.drive.hang(at: .closing) }
            camera.happen(.interrupted(.phoneCall))
        case .full, .unplugged:
            if end == .full {
                // The last frame is in the file.
                try await Task.sleep(for: .milliseconds(300))
                rig.drive.isFull = true
            } else {
                // Safe on the drive every ten seconds.
                try await Task.sleep(for: .seconds(12))
                rig.drive.plug(false)
            }
            try await until("stopped by itself") { storage.takeNotice != nil }
            camera.happen(.recordingFailed("the only file stopped"))
        }
        try await until("the card") { rig.host.cut != nil }
        switch end {
        case .closing:
            #expect(text() == "Il supporto sta ancora scrivendo. Non staccarlo.")
            rig.drive.release(.closing)
            try await until("closed") { storage.closingNotice == nil }
            #expect(text().hasSuffix("è salvo sul supporto."))
        case .whole:
            // A slow computer closes it late.
            try await until("closed") { storage.closingNotice == nil }
            #expect(text() == "Il video di 01:21 è salvo sul supporto.")
        case .full: #expect(text() == "Supporto pieno. La ripresa si è fermata. Il file Log è salvo fino a 1:20.")
        case .unplugged:
            #expect(text() == "Supporto scollegato. La ripresa si è fermata. Il file Log è salvo fino a 1:09.")
            // Pulled out before anything was safe there: no file at all.
            let nothing = ClosedRecording(seconds: 0, files: 0, cause: .failure, problem: .empty)
            #expect(rig.host.cutText(nothing).hasPrefix("Supporto scollegato."), "not «prima della prima immagine»")
        }
        #expect(!text().contains("regia") && !text().contains("galleria"))
    }

    @Test("frames lost: said after «Video salvato», and again until it was there for its whole time")
    func framesLost() async throws {
        let rig = try await opened(.byItself, .log, FixtureDrive.target, messageSeconds: 1)
        func isSaid() -> Bool { rig.host.message?.title == "12 fotogrammi persi" }
        await rig.host.record()
        await rig.host.toggleRecording()
        try await until("saved") { rig.host.message?.title.hasPrefix("Video salvato") == true }
        try rig.controller.storage.pretend(lost: 12)
        try await until("its turn") { isSaid() }
        let answer = CameraNotice(tone: .good, title: "Preset salvato")
        rig.host.show(answer)
        #expect(rig.host.message == answer)
        try await until("after the answer") { isSaid() }
        rig.model.sheet = .settings
        try await until("nobody read it") { rig.host.message == nil }
        rig.model.sheet = nil
        try await until("after the sheet") { isSaid() }
        try await until("read") { rig.host.message == nil }
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.host.message == nil && rig.host.waitingNotices.isEmpty)
    }

    @Test("frames lost by the only file, on the drive, of a take that was cut: said after the card")
    func framesLostAfterACut() async throws {
        let rig = try await opened(.notInUse, .log, FixtureDrive.target, messageSeconds: 1)
        await rig.host.record()
        try #require(rig.host.driver as? FixtureCamera).happen(.interrupted(.phoneCall))
        try await until("the card") { rig.host.cut != nil }
        try rig.controller.storage.pretend(lost: 12)
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.host.message == nil)
        rig.host.dismissCut()
        try await until("said") { rig.host.message?.title == "12 fotogrammi persi" }
    }

    @Test("pulled out while recording, with a clean screen: the controls come back and say it")
    func pulled() async throws {
        let rig = try await opened(.byItself, .log, FixtureDrive.target)
        await rig.host.record()
        rig.host.hideControls()
        #expect(rig.host.isClean)
        rig.drive.plug(false)
        try await until("said") { rig.host.message?.title == "Supporto scollegato" }
        #expect(!rig.host.isClean && rig.host.isRecording)
        await rig.host.toggleRecording()
        #expect(rig.files().contains("regia: Standard"))
    }

    @Test(
        "the Log was not copied: only that is in the app alone, and nothing is said of the other file",
        arguments: [RegiaUse.byItself, .byHand])
    func logNotCopied(_ regia: RegiaUse) async throws {
        let rig = try await opened(regia, .log, .gallery, messageSeconds: 60)
        rig.gallery.refusesLogs = true
        await rig.host.record()
        await rig.host.toggleRecording()
        await rig.host.copied()
        try await until("said") { rig.host.message?.title == "Il file Log è solo nell'app" }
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
        #expect(text.contains(log.originalName) && text.hasSuffix("Interrotto sul supporto Samsung T7: IMG_0007.MOV."))
    }

    // MARK: - Never queued

    @Test(
        "the gallery copy of the operator's file picked by hand: never that one; its Standard is, and that works",
        arguments: [
            FileFormat.log, FileFormat(.hevc, .hdr, megabits: 60), FileFormat(.hevc, .rec709, megabits: 60),
            FileFormat(.h264, .rec709, megabits: 60), FileFormat(.proRes(.hq), .rec709),
        ])
    func pickedOriginal(_ format: FileFormat) throws {
        let store = try RecordingStore(
            root: FileManager.default.temporaryDirectory.appendingPathComponent("storage-\(UUID().uuidString)"))
        var archive = CameraArchive(store: store)
        archive.isInGallery = { _ in true }
        let videos = PhotoVideoSource(camera: archive)
        func add(_ kind: RecordingKind, copy: String? = nil) throws -> StoredRecording {
            let item = try store.begin(at: Date(), galleryCopy: copy != nil, kind: kind)
            try Data([1]).write(to: store.movieURL(item.id))
            try store.finish(item.id)
            if let copy { try store.setGallery(item.id, .saved(localIdentifier: copy)) }
            return item
        }
        func picked(_ id: String) -> String? { videos.transfer(forLocalIdentifier: id, automatic: false)?.recordingID }
        _ = try add(RecordingKind(format: format, isForRegia: false, take: UUID()), copy: "alone")
        #expect(picked("alone") == nil && videos.isOriginal(localIdentifier: "alone") && archive.toSend().isEmpty)

        let take = UUID()
        _ = try add(RecordingKind(format: format, isForRegia: false, take: take), copy: "log")
        let standard = try add(RecordingKind(take: take), copy: "standard")
        #expect(picked("log") == standard.recordingID && videos.isOriginal(localIdentifier: "log"))
        #expect(picked("standard") == standard.recordingID && !videos.isOriginal(localIdentifier: "standard"))
        archive.removed(recordingID: standard.recordingID, deletingVideo: false)
        #expect(!store.hasMovie(standard.id) && archive.chunkSource(assetID: standard.assetID) is PhotoChunkSource)

        // Its Standard is not in the gallery: picking the Log is the only way.
        let sent = UUID()
        _ = try add(RecordingKind(format: format, isForRegia: false, take: sent), copy: "log2")
        let inTheApp = try add(RecordingKind(take: sent))
        #expect(picked("log2") == inTheApp.recordingID && !videos.isOriginal(localIdentifier: "log2"))
        #expect(!videos.isOriginal(localIdentifier: "stranger"))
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
