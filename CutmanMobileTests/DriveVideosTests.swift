import CutmanAppModel
import CutmanCamera
import Foundation
import Testing

@testable import CutmanMobile

/// «Video sul supporto»: what the operator does and is told. Which file may be
/// deleted is in the tests of the package (`DriveShelfTests`).
@MainActor
@Suite("Videos on the storage", .serialized, .timeLimit(.minutes(2)))
struct DriveVideosTests {
    @MainActor
    private struct Rig {
        let host: CameraHost
        let model: AppModel
        let store: RecordingStore
        let drive: FixtureDrive
        let desk: DriveVideosDesk
        /// The newest first.
        var ids: [UUID]

        var videos: [DriveVideo] { desk.shelf.videos ?? [] }
        func url(_ index: Int) -> URL {
            drive.folder.appendingPathComponent(store.recording(ids[index])?.kind.drive?.fileName ?? "?")
        }
        func isThere(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    }

    /// The camera on, a drive with so many videos, and the page open.
    private func opened(_ count: Int = 3) async throws -> Rig {
        let store = try RecordingStore(
            root: FileManager.default.temporaryDirectory.appendingPathComponent("videos-\(UUID().uuidString)"))
        let drive = try FixtureDrive()
        let model = Fixture.cameraReady.makeModel()
        let host = CameraHost(
            model: model,
            parts: CameraParts(
                makeDriver: { FixtureCamera(hasLog: true, now: { Date() }) }, store: store, drives: drive,
                saveCopy: { _ in true }, permissions: CameraPermissions(answer: { _ in .granted }, ask: { _ in }),
                memory: InMemoryKeyValueStore(), freeSpace: { 200_000_000_000 },
                battery: { BatteryReading(percent: 80, isCharging: false) }, messageSeconds: 60))
        host.scene(isActive: true, isBackground: false)
        await host.settled()
        let desk = try #require(host.driveVideos)
        await CameraLooksTests.until("the drive is there") { !desk.storage.drives.isEmpty }
        let ids = try await DriveVideosFixture.fill(store, drive, Array(DriveVideosFixture.evening.prefix(count)))
        host.settingsPage = .driveVideos
        model.sheet = .settings
        await desk.opened()
        let rig = Rig(host: host, model: model, store: store, drive: drive, desk: desk, ids: ids)
        #expect(rig.videos.map(\.id) == ids && rig.videos.allSatisfy { $0.state == .ready })
        return rig
    }

    // MARK: - Texts

    @Test("the words of the list")
    func words() throws {
        let zone = try #require(TimeZone(identifier: "Europe/Rome"))
        let now = try Date("2026-12-26T09:00:00+01:00", strategy: .iso8601)
        func when(_ text: String, _ language: ScreenLanguage = .italian) throws -> String {
            DriveVideoWords.when(
                try Date(text, strategy: .iso8601), now: now, timeZone: zone, in: language, locale: Locale(identifier: "en_US"))
        }
        #expect(try when("2026-12-26T00:05:00+01:00") == "Oggi, 0:05")
        #expect(try when("2026-12-25T21:14:00+01:00") == "Ieri, 21:14")
        #expect(try when("2026-12-24T21:14:00+01:00") == "24 dic, 21:14")
        #expect(try when("2026-12-24T21:14:00+01:00", .english).hasPrefix("Dec 24, 9:14"))
        #expect(DriveVideoWords.summary(count: 8, bytes: 56_300_000_000, free: 900_000_000_000) == "8 video · 56 GB · 900 GB liberi")
        #expect(DriveVideoWords.summary(count: 0, bytes: 0, free: nil) == "0 video")
        #expect(DriveVideoWords.deleteButton(count: 3, bytes: 51_200_000_000) == "Elimina 3 video · 51 GB")
        #expect(DriveVideoWords.working(nil) == "Elimino…" && DriveVideoWords.working((0, 1)) == "Elimino…")
        #expect(DriveVideoWords.working((1, 3)) == "Elimino 2 di 3…" && DriveVideoWords.working((3, 3)) == "Elimino 3 di 3…")
        #expect([46, 192, 3725].map(DriveVideoWords.length) == ["0:46", "3:12", "1:02:05"])
        #expect(DriveVideoWords.deleted(count: 1) == "1 video eliminato dal supporto")
        #expect(DriveVideoWords.deleted(count: 2) == "2 video eliminati dal supporto")
    }

    @Test("the question: how many, how much, no way back, and what the regia has not got")
    func question() async throws {
        let rig = try await opened(2)
        let one = DriveVideoWords.askText([rig.videos[0]], DriveCopies(nowhere: 1))
        #expect(one == "Si liberano 17 GB. Dal supporto sparisce subito e non si recupera.")
        let two = DriveVideoWords.askText(rig.videos, DriveCopies(toSend: 1, inRegia: 1))
        #expect(two.hasPrefix("Si liberano 31 GB. Dal supporto spariscono subito e non si recuperano. Quello che ha la regia resta."))
        #expect(two.hasSuffix("1 video è ancora da inviare alla regia: il suo Standard è sul telefono, non si tocca."))
        #expect(DriveVideoWords.askTitle(count: 2) == "Eliminare 2 video?")
    }

    @Test("the only copy left: said before everything else, of one, of all, of some")
    func onlyCopy() async throws {
        #expect(DriveVideoWords.onlyCopy(DriveCopies(toSend: 1, inRegia: 1), of: 2) == nil)
        #expect(
            DriveVideoWords.onlyCopy(DriveCopies(nowhere: 1), of: 1)
                == "Per l'app è l'unica copia: non è in regia, né sul telefono, né in galleria.")
        #expect(DriveVideoWords.onlyCopy(DriveCopies(nowhere: 3), of: 3)?.hasPrefix("Per l'app sono le uniche copie") == true)
        #expect(DriveVideoWords.onlyCopy(DriveCopies(nowhere: 1), of: 3)?.hasPrefix("1 di questi video, per l'app, non ha") == true)
        #expect(DriveVideoWords.onlyCopy(DriveCopies(nowhere: 2), of: 3)?.hasPrefix("2 di questi video, per l'app, non hanno") == true)
        let rig = try await opened(2)
        // One has its Standard on the phone.
        let take = try #require(rig.store.recording(rig.ids[1])?.kind.take)
        let standard = try rig.store.begin(at: Date(), galleryCopy: false, kind: RecordingKind(take: take)).id
        try Data([1]).write(to: rig.store.movieURL(standard))
        try rig.store.finish(standard)
        rig.desk.select(true)
        rig.videos.forEach(rig.desk.tap)
        rig.desk.askForPicked()
        #expect(rig.desk.copies == DriveCopies(toSend: 1, nowhere: 1))
        try FileManager.default.removeItem(at: rig.store.movieURL(standard))
        rig.desk.dismiss()
        rig.desk.askForPicked()
        #expect(rig.desk.copies == DriveCopies(nowhere: 2))
    }

    @Test("every format has its name: short in the list, with its rate over the video")
    func formats() async throws {
        var video = try await opened(1).videos[0]
        let all: [(FileFormat, String, String)] = [
            (.standard, "Standard", "Standard"), (.log, "Log", "Log"), (.logProRes, "Log ProRes", "Log ProRes"),
            (FileFormat(.hevc, .hdr, megabits: 60), "HEVC HDR", "HEVC HDR 60 Mb/s"),
            (FileFormat(.h264, .rec709, megabits: 30), "H.264", "H.264 30 Mb/s"),
            (FileFormat(.proRes(.lt), .log), "ProRes LT Log", "ProRes LT Log"),
            (FileFormat(.proRes(.proxy), .hdr), "ProRes Proxy HDR", "ProRes Proxy HDR"),
        ]
        for (format, short, full) in all {
            video.format = format
            #expect(DriveVideoWords.line(video) == short + " · 17 GB")
            #expect(DriveVideoWords.weight(video, isFull: true) == full + " · 17 GB")
        }
    }

    @Test("«File» knows how many there are before the page is opened")
    func row() async throws {
        let rig = try await opened()
        rig.desk.closed()
        try FileManager.default.removeItem(at: rig.url(0))
        await rig.desk.shelf.count()
        #expect(SettingsPage.driveVideos.value(rig.host) == "2", "one was deleted from a computer")
        #expect(rig.desk.shelf.pictures.isEmpty)
    }

    @Test("every reason has its own words, and none says SSD")
    func reasons() {
        let all: [DriveRefusal] = [
            .recording, .inUse(.writing), .inUse(.makingStandard), .inUse(.checking), .gone, .changed, .disconnected, .notAllowed,
            .failed,
        ]
        let words = all.map(DriveVideoWords.why)
        #expect(Set(words).count == all.count && words.allSatisfy { !$0.isEmpty && !$0.contains("SSD") })
        #expect(SettingsPage.driveVideos.title == "Video sul supporto" && SettingsPage.driveVideos.parent == .file)
        #expect(!SettingsPage.list.contains(.driveVideos))
    }

    // MARK: - Deleting

    @Test("choose two, say no, say yes: those two go, and it says so")
    func deleteTwo() async throws {
        let rig = try await opened()
        let (desk, urls) = (rig.desk, (0..<3).map(rig.url))
        #expect(SettingsPage.driveVideos.value(rig.host) == "3")
        desk.askForPicked()
        #expect(desk.card == nil, "nothing is chosen")
        desk.select(true)
        for index in [0, 2, 1, 1] { desk.tap(rig.videos[index]) }
        #expect(desk.picked.map(\.id) == [rig.ids[0], rig.ids[2]] && desk.watching == nil)
        desk.askForPicked()
        #expect(desk.card == .ask([rig.videos[0], rig.videos[2]]) && desk.isCovering)
        desk.dismiss()
        await desk.settled()
        #expect(desk.card == nil && desk.picked.count == 2 && urls.allSatisfy(rig.isThere), "still chosen, nothing gone")
        desk.askForPicked()
        desk.confirm()
        #expect(desk.card == .working)
        desk.dismiss()
        #expect(desk.card == .working, "it cannot be sent away while it works")
        await desk.settled()
        #expect(desk.card == nil && !desk.isSelecting && desk.picked.isEmpty)
        #expect(desk.said?.title == "2 video eliminati dal supporto" && desk.said?.detail == "Liberati 19 GB.")
        #expect(urls.map(rig.isThere) == [false, true, false] && rig.videos.map(\.id) == [rig.ids[1]])
        #expect(rig.isThere(rig.drive.folder.appendingPathComponent("vacanze.MOV")))
        #expect(rig.host.controller?.state == .ready)
    }

    @Test("one of them cannot go: which, and why; the others went")
    func partial() async throws {
        let rig = try await opened()
        rig.desk.select(true)
        rig.videos.forEach(rig.desk.tap)
        rig.desk.askForPicked()
        try FileManager.default.removeItem(at: rig.url(1))
        rig.desk.confirm()
        await rig.desk.settled()
        guard case .partial(let result) = rig.desk.card else {
            Issue.record("\(String(describing: rig.desk.card))")
            return
        }
        #expect(result.kept.map(\.id) == [rig.ids[1]] && result.kept.first?.why == .gone && result.deleted.count == 2)
        #expect(DriveVideoWords.keptTitle(result) == "Eliminati 2 di 3" && rig.desk.said == nil)
        rig.desk.dismiss()
        #expect(rig.desk.card == nil && rig.videos.map(\.state) == [.gone])
        // The row that is left: out of the list after a yes.
        let left = rig.videos[0]
        #expect(DriveVideoWords.line(left) == "Non c'è più")
        rig.desk.tap(left)
        #expect(rig.desk.card == .forget(left))
        #expect(DriveVideoWords.forgetText(left).contains("non è più su Samsung T7"))
        rig.desk.forget()
        #expect(rig.videos.isEmpty && rig.desk.card == nil && rig.desk.said?.title == "Tolto dall'elenco")
        #expect(rig.store.originals.isEmpty)
    }

    @Test("a file the app is still using: it says so, and is not chosen")
    func inUse() async throws {
        var rig = try await opened(1)
        let url = rig.drive.folder.appendingPathComponent("IMG_0300.MOV")
        try Data([1]).write(to: url)
        let kind = RecordingKind(isForRegia: false, drive: DriveFile(driveName: "Samsung T7", fileName: "IMG_0300.MOV"))
        let item = try rig.store.begin(at: Date(), galleryCopy: false, kind: kind)
        rig.store.pretend(item.id, isAt: ScopedFile(own: url))
        rig.ids.append(item.id)
        await rig.desk.shelf.refresh()
        let video = try #require(rig.videos.first { $0.id == item.id })
        #expect(DriveVideoWords.line(video) == "Ancora in scrittura")
        rig.desk.tap(video)
        #expect(rig.desk.watching == nil && rig.model.toast.current?.text == "L'app lo sta ancora scrivendo: riprova tra poco.")
        rig.desk.select(true)
        rig.desk.tap(video)
        #expect(rig.desk.picked.isEmpty && rig.isThere(url))
    }

    // MARK: - Watching

    @Test("played from the drive with the camera closed, and deleted from there")
    func watch() async throws {
        let rig = try await opened(2)
        let desk = rig.desk
        desk.tap(rig.videos[0])
        let watch = try #require(desk.watching)
        await CameraLooksTests.until("it plays") { watch.state == .ready && watch.isPlaying }
        #expect(!rig.host.isOpen && abs(watch.length - 192) < 1)
        watch.seek(to: 100)
        await CameraLooksTests.until("it is there") { watch.position >= 99 && watch.position < 110 }
        watch.pause()
        #expect(!watch.isPlaying)
        let still = watch.position
        try await Task.sleep(for: .milliseconds(400))
        #expect(abs(watch.position - still) < 0.2)
        watch.toggle()
        #expect(watch.isPlaying)
        // Nothing of it on the phone.
        #expect(!rig.store.hasMovie(rig.ids[0]))

        desk.askForWatched()
        #expect(!watch.isPlaying && desk.card == .ask([rig.videos[0]]))
        desk.dismiss()
        #expect(desk.watching === watch, "«Tieni» goes back to the video")
        let url = rig.url(0)
        desk.askForWatched()
        desk.confirm()
        await desk.settled()
        #expect(desk.watching == nil && desk.card == nil && !rig.isThere(url) && rig.videos.map(\.id) == [rig.ids[1]])
        #expect(desk.said?.title == "1 video eliminato dal supporto")
        #expect(rig.host.isOpen && rig.host.controller?.state == .ready, "the camera is back")
    }

    @Test("closed before it opened, and opened again at once")
    func watchInAHurry() async throws {
        let rig = try await opened(2)
        rig.desk.tap(rig.videos[0])
        rig.desk.closeVideo()
        rig.desk.tap(rig.videos[1])
        let watch = try #require(rig.desk.watching)
        await CameraLooksTests.until("the second plays") { watch.state == .ready }
        #expect(watch.video.id == rig.ids[1] && !rig.host.isOpen)
        rig.desk.closeVideo()
        await rig.desk.settled()
        #expect(rig.host.isOpen && rig.host.controller?.state == .ready)
    }

    @Test("unplugged: the video, the question and the list say so, and nothing breaks")
    func unplugged() async throws {
        let rig = try await opened(2)
        let (desk, first) = (rig.desk, rig.videos[0])
        desk.tap(first)
        let watch = try #require(desk.watching)
        await CameraLooksTests.until("it plays") { watch.state == .ready }
        rig.drive.plug(false)
        await CameraLooksTests.until("the drive is gone") { desk.storage.drives.isEmpty }
        await desk.drivesChanged()
        #expect(watch.state == .stopped(.disconnected) && !watch.isPlaying && desk.shelf.videos == nil)
        watch.toggle()
        #expect(!watch.isPlaying)
        desk.closeVideo()
        await desk.settled()
        // Back, and away again under the question.
        rig.drive.plug(true)
        await CameraLooksTests.until("the drive is back") { !desk.storage.drives.isEmpty }
        await desk.drivesChanged()
        #expect(rig.videos.count == 2)
        desk.select(true)
        desk.tap(rig.videos[0])
        desk.askForPicked()
        rig.drive.plug(false)
        await CameraLooksTests.until("the drive is gone") { desk.storage.drives.isEmpty }
        await desk.drivesChanged()
        #expect(desk.card == nil && !desk.isSelecting && desk.shelf.videos == nil)
        #expect(rig.model.toast.current?.text == "Il supporto non è collegato.")
        #expect(rig.isThere(rig.url(0)) && rig.isThere(rig.url(1)))
    }

    @Test("unplugged just after «Elimina»: nothing was deleted, and nothing says so")
    func unpluggedAfterTheAnswer() async throws {
        let rig = try await opened(2)
        let desk = rig.desk
        desk.select(true)
        desk.tap(rig.videos[0])
        desk.askForPicked()
        rig.drive.plug(false)
        await CameraLooksTests.until("the drive is gone") { desk.storage.drives.isEmpty }
        desk.confirm()
        // The list goes before the first one is deleted.
        await desk.shelf.refresh()
        await desk.settled()
        #expect(desk.card == nil && desk.said == nil && !desk.isSelecting)
        #expect(rig.model.toast.current?.text == "Il supporto non è collegato.")
        #expect(rig.isThere(rig.url(0)) && rig.isThere(rig.url(1)))
    }

    // MARK: - With the camera

    @Test("a take on the drive is in the list; while the camera records there is none")
    func recordings() async throws {
        let rig = try await opened(1)
        await rig.host.change { $0.saveFormat = .log }
        rig.host.save(to: FixtureDrive.target)
        await rig.host.controller?.storage.checkIfNeeded()
        rig.desk.closed()
        rig.model.sheet = nil
        await rig.host.record()
        #expect(rig.host.controller?.state == .recording)
        await rig.desk.opened()
        guard case .failure(.recording) = await rig.desk.shelf.file(of: rig.ids[0]) else {
            Issue.record("the drive is the camera's")
            return
        }
        rig.desk.shelf.fileClosed()
        #expect(await rig.desk.shelf.delete(rig.ids).deleted.isEmpty && rig.isThere(rig.url(0)))
        await rig.host.toggleRecording()
        await rig.desk.shelf.refresh()
        await CameraLooksTests.until("the new one is ready") { rig.videos.first { $0.id != rig.ids[0] }?.state == .ready }
        #expect(rig.videos.count == 2 && rig.videos.contains { $0.format == .log })
    }
}
