import CutmanAppModel
import CutmanCamera
import Foundation
import Testing

@testable import CutmanMobile

/// What the top bar and the pages say of the files and of the SSD.
@MainActor
@Suite("Files of a take")
struct TakeSignsTests {
    private static let ssd = FixtureDrive.ssd

    private func plan(
        _ format: FileFormat, _ target: SaveTarget = FixtureDrive.target, regia: RegiaUse = .byItself,
        drives: [ExternalDrive] = [ssd], notWritable: Set<String> = [], access: DriveAccess = .granted
    ) -> TakePlan {
        TakePlan(
            format: format, target: target, now: Self.now(regia),
            drives: drives, notWritable: notWritable, access: access)
    }

    private static func now(_ regia: RegiaUse) -> SaveConditions {
        SaveConditions(regia: regia, hasDrives: true, phone: PhoneStorage(isLarge: true))
    }

    // MARK: - The top bar

    @Test("the format of the operator's file in a word, and the minutes in yellow with ProRes on the phone")
    func badges() {
        func signs(_ format: FileFormat, _ target: SaveTarget = .gallery) -> TakeSigns {
            TakeSigns(plan(format, target), minutes: 20, space: .enough, isRoomy: false)
        }
        let words: [(FileFormat, String)] = [
            (.log, "LOG"), (.logProRes, "PRORES"), (FileFormat(.proRes(.lt), .rec709), "PRORES"),
            (FileFormat(.hevc, .hdr, megabits: 60), "HDR"), (FileFormat(.h264, .rec709, megabits: 30), "H.264"),
            (FileFormat(.hevc, .rec709, megabits: 30), "HEVC"),
        ]
        for (format, word) in words {
            let signs = signs(format)
            #expect(signs.badge == format && signs.minutes == 20)
            #expect(TakeSignsView.short(format) == word)
            #expect(signs.areMinutesShort == format.isProRes)
        }
        #expect(!signs(.logProRes, FixtureDrive.target).areMinutesShort, "the phone writes only the Standard")
    }

    @Test("no Log and no drive: as before, the minutes only where there is room or when they are few")
    func standard() {
        let plan = plan(.standard, .gallery)
        let wide = TakeSigns(plan, minutes: 138, space: .enough, isRoomy: true)
        #expect(!wide.hasFiles && wide.minutes == 138)
        #expect(TakeSigns(plan, minutes: 138, space: .enough, isRoomy: false).minutes == nil)
        #expect(TakeSigns(plan, minutes: 7, space: .warning(minutes: 7), isRoomy: false).minutes == 7)
    }

    @Test("the drive's minutes take the place of the phone's, until those are fewer or low")
    func shorter() {
        let plan = plan(.log)
        let usual = TakeSigns(plan, driveMinutes: 200, minutes: 300, space: .enough, isRoomy: true)
        #expect(usual.badge == .log && usual.drive?.text == "3 h 20" && usual.minutes == nil)
        #expect(TakeSigns(plan, driveMinutes: 200, minutes: 60, space: .enough, isRoomy: false).minutes == 60)
        #expect(TakeSigns(plan, driveMinutes: 5, minutes: 8, space: .warning(minutes: 8), isRoomy: false).minutes == 8)
        #expect(TakeSigns(plan, driveMinutes: 5, minutes: 300, space: .enough, isRoomy: false).drive?.isTrouble == true)
    }

    @Test("without the minutes of the drive its gigabytes, and the phone's minutes too")
    func gigabytes() {
        let signs = TakeSigns(plan(.log), free: 812_000_000_000, minutes: 60, space: .enough, isRoomy: false)
        #expect(signs.drive?.text == "812 GB" && signs.minutes == 60)
    }

    @Test("only on the drive: the minutes are the drive's, said once")
    func onlyDrive() {
        let signs = TakeSigns(plan(.log, regia: .notInUse), driveMinutes: 50, minutes: 50, space: .enough, isRoomy: true)
        #expect(signs.drive?.text == "50 min" && signs.minutes == nil)
    }

    @Test("a drive that takes nothing says why, and the phone's minutes come back")
    func trouble() {
        let missing = TakeSigns(plan(.log, drives: []), minutes: 60, space: .enough, isRoomy: false)
        #expect(missing.drive == .init(text: "Scollegato", spoken: "Supporto: scollegato", isTrouble: true))
        #expect(missing.badge == nil, "it records a Standard")
        #expect(missing.minutes == 60)
        let denied = TakeSigns(plan(.log, access: .denied), minutes: 60, space: .enough, isRoomy: false)
        #expect(denied.drive?.text == "Senza permesso")
        let readOnly = TakeSigns(
            plan(.log, notWritable: ["T7"]), driveMinutes: 5000, minutes: 60, space: .enough, isRoomy: false)
        #expect(readOnly.drive == .init(text: "Non scrivibile", spoken: "Supporto: non scrivibile", isTrouble: true))
        #expect(readOnly.badge == nil && readOnly.minutes == 60, "never «oltre 24 h»")
        let stopped = TakeSigns(plan(.log), stop: .disconnected, minutes: 60, space: .enough, isRoomy: false)
        #expect(stopped.badge == .log && stopped.isBadgeOff && stopped.drive?.text == "Scollegato" && stopped.minutes == 60)
    }

    @Test("above a day the minutes are not counted")
    func aDay() {
        #expect(CameraWords.minutes(24 * 60) == "24 h 00" && CameraWords.minutes(24 * 60 + 1) == "oltre 24 h")
        #expect(CameraWords.minutesSpoken(273_089 * 60) == "Restano oltre 24 ore di registrazione")
    }

    @Test("it did not open: no time left there, and the phone's only when it writes too")
    func shut() {
        let alone = TakeSigns(
            plan(.log, regia: .notInUse), isDriveShut: true, driveMinutes: 5000, minutes: 5000, space: .enough, isRoomy: true)
        #expect(alone.drive?.text == "Non si apre" && alone.drive?.isTrouble == true && alone.minutes == nil)
        #expect(alone.badge == .log && !alone.isBadgeOff)
        let both = TakeSigns(plan(.log), isDriveShut: true, driveMinutes: 5000, minutes: 60, space: .enough, isRoomy: true)
        #expect(both.drive?.text == "Non si apre" && both.minutes == 60)
    }

    // MARK: - The pages

    @Test("«Allo stop»: every file and where it goes, as in the plan")
    func files() {
        func files(
            _ format: FileFormat, _ target: SaveTarget = FixtureDrive.target, _ regia: RegiaUse = .byItself,
            drives: [ExternalDrive] = [Self.ssd], lut: String? = nil
        ) -> [String] {
            TakeFile.files(
                of: plan(format, target, regia: regia, drives: drives), regia: regia, lut: lut,
                rates: FormatRates(nominal: 200_000_000, resolution: .uhd4K, fps: 30)
            ).map { "\($0.name): \($0.place)" }
        }
        #expect(files(.log, lut: "Contrasto") == [
            "File 1 · Standard: Alla regia, leggero, con il LUT Contrasto", "File 2 · HEVC · Log: Solo a te, sul supporto",
        ], "never a LUT in a Log")
        let rec709 = FileFormat(.h264, .rec709, megabits: 60)
        #expect(files(rec709, .gallery, lut: "Contrasto") == [
            "File 1 · Standard: Alla regia, leggero, con il LUT Contrasto",
            "File 2 · H.264 · Rec.709: Solo a te, in galleria, con il LUT Contrasto",
        ])
        #expect(files(.standard, .gallery) == ["File 1 · Standard: Alla regia e in galleria, senza LUT"])
        #expect(files(.standard) == ["File 1 · Standard: Alla regia e sul supporto, senza LUT"], "the same video, once")
        #expect(files(.standard, .noCopy) == ["File 1 · Standard: Solo alla regia, senza LUT"])
        // The regia not in use: only the chosen one.
        #expect(files(.standard, .gallery, .notInUse) == ["File 1 · Standard: In galleria, senza LUT"])
        #expect(files(.standard, FixtureDrive.target, .notInUse) == ["File 1 · Standard: Sul supporto, senza LUT"])
        #expect(files(.log, .gallery, .notInUse) == ["File 1 · HEVC · Log: In galleria"])
        #expect(files(.logProRes, FixtureDrive.target, .notInUse) == ["File 1 · ProRes HQ · Log: Sul supporto"])
        #expect(files(.log, drives: []) == ["File 1 · Standard: Solo alla regia, senza LUT"], "where the take really goes")
        // «Invio automatico» off: the same files.
        let byHand = "File 1 · Standard: In galleria, alla regia lo mandi tu, senza LUT"
        #expect(files(.log, .gallery, .byHand) == [byHand, "File 2 · HEVC · Log: Solo a te, in galleria"])
        #expect(files(.log, FixtureDrive.target, .byHand, drives: []) == [byHand])
        #expect(files(.standard, FixtureDrive.target, .byHand) == [
            "File 1 · Standard: In galleria e sul supporto, alla regia lo mandi tu, senza LUT"
        ])
    }

    @Test("a weight: two figures after the comma under a gigabyte, one above")
    func weights() {
        #expect(CameraWords.weight(196_000_000) == "0,20 GB/min")
        #expect(CameraWords.weight(450_000_000) == "0,45 GB/min")
        #expect(CameraWords.weight(5_300_000_000) == "5,3 GB/min")
        #expect(CameraWords.weight(1_000) == "0,01 GB/min", "never nothing")
    }

    @Test("what a drive is good for")
    func drives() {
        func state(_ drive: ExternalDrive, busy: Bool = false, slow: String? = nil) -> DriveState {
            DriveState(drive, isBusy: busy, isTested: false, tooSlow: slow)
        }
        var drive = Self.ssd
        #expect(state(drive).detail == "900 GB liberi" && state(drive).warning == nil)
        #expect(state(drive, slow: "Troppo lento").warning == "Troppo lento")
        #expect(state(drive, busy: true).warning?.hasPrefix("Non risponde") == true)
        func readOnly(_ volume: DriveVolume) -> DriveState {
            DriveState(drive, isBusy: false, notWritable: volume, isTested: false, tooSlow: nil)
        }
        #expect(readOnly(DriveVolume(format: "NTFS")).detail == "900 GB liberi · NTFS")
        #expect(readOnly(DriveVolume()).detail == "900 GB liberi" && !readOnly(DriveVolume()).isUsable)
        #expect(readOnly(DriveVolume()).warning?.contains("Formattarlo cancella tutto quello che contiene.") == true)
        drive.isRecommended = false
        #expect(state(drive).warning?.hasPrefix("Lento") == true && state(drive).isUsable)
        drive.freeBytes = 1_000_000_000
        #expect(state(drive).warning?.hasPrefix("Pieno") == true && !state(drive).isUsable)
    }

    private func opened(
        _ drives: [ExternalDrive] = [ssd], hasLog: Bool = true, total: Int64? = 256_000_000_000
    ) async throws -> CameraHost {
        let model = Fixture.cameraReady.makeModel()
        let store = try RecordingStore(
            root: FileManager.default.temporaryDirectory.appendingPathComponent("signs-\(UUID().uuidString)"))
        let host = CameraHost(
            model: model,
            parts: CameraParts(
                makeDriver: { FixtureCamera(hasLog: hasLog, now: { Date() }) }, store: store,
                drives: try FixtureDrive(drives), saveCopy: { _ in true },
                permissions: CameraPermissions(answer: { _ in .granted }, ask: { _ in }),
                memory: InMemoryKeyValueStore(), freeSpace: { 200_000_000_000 }, totalSpace: { total },
                battery: { nil }))
        host.scene(isActive: true, isBackground: false)
        await host.settled()
        for _ in 0..<200 where host.controller?.storage.drives.count != drives.count {
            try await Task.sleep(for: .milliseconds(25))
        }
        // The real test of the speed writes gigabytes.
        for one in drives { host.controller?.storage.pretend(DriveSpeed(bytesPerSecond: 60e6), of: one.id) }
        return host
    }

    @Test("ProRes on the phone up to 4K 30, then off with the reason until a drive is chosen; a slow one says so")
    func proRes() async throws {
        let host = try await opened()
        #expect(host.refusal(of: .log) == nil && host.refusal(of: .logProRes) == nil)
        await host.change { $0.saveFormat = .logProRes }
        #expect(host.refusal(of: .gallery) == nil && host.controller?.nextPlan.hasProResOnPhone == true)
        #expect(SettingsPage.format.value(host) == "4K 30 · Log ProRes")
        await host.change { $0.wantedFPS = 60 }
        #expect(host.refusal(of: .logProRes)?.hasPrefix("Sul telefono il ProRes arriva a 4K 30. Scendi a 4K 30") == true)
        #expect(host.refusal(of: .gallery) == host.refusal(of: .logProRes))
        host.save(to: .drive(id: "gone", name: "Altro"))
        #expect(host.refusal(of: .logProRes) == nil, "it may come back before the take")
        host.save(to: FixtureDrive.target)
        #expect(host.refusal(of: .logProRes) == nil)
        #expect(host.driveTooSlow?.hasPrefix("Troppo lento per il ProRes HQ 4K 60") == true)
        await host.change { $0.saveFormat = .log }
        #expect(host.driveTooSlow == nil)
        #expect(SettingsPage.file.value(host) == "Samsung T7")
    }

    @Test("ProRes on a phone of 128 GB: not in 4K, in 1080p yes")
    func proResOnASmallOne() async throws {
        let host = try await opened(total: 128_000_000_000)
        #expect(host.refusal(of: .logProRes)?.contains("arriva a 1080p 30") == true)
        await host.change { $0.resolution = .hd1080 }
        #expect(host.refusal(of: .logProRes) == nil)
    }

    @Test("without Log and HDR in this lens and format: off, and why")
    func noLog() async throws {
        let host = try await opened([], hasLog: false)
        #expect(host.refusal(of: .standard) == nil)
        for format in [FileFormat.log, FileFormat(.hevc, .hdr, megabits: 60)] {
            #expect(host.refusal(of: format) == "Non disponibile con questo obiettivo, risoluzione e FPS.")
        }
        #expect(host.refusal(of: FileFormat(.proRes(.lt), .rec709)) == nil)
    }

    @Test("a custom format that this lens does not have any more: said, and the take is a Standard")
    func customWithoutItsColours() async throws {
        let host = try await opened([], hasLog: false)
        await host.change {
            $0.saveFormat = .custom
            $0.custom.colour = .hdr
        }
        #expect(host.beforeTakeNotice?.title == "HEVC HDR non disponibile")
        #expect(host.controller?.nextPlan.second == nil)
        #expect(SettingsPage.format.value(host) == "4K 30 · HEVC HDR")
    }

    @Test("no copy at all: only when the regia gets the video")
    func noCopy() async throws {
        let host = try await opened([])
        #expect(host.refusal(of: .noCopy) == nil)
        await host.model.setAutoSend(false)
        #expect(host.refusal(of: .noCopy)?.hasPrefix("L'invio automatico è spento") == true)
        host.save(to: FixtureDrive.target)
        #expect(SettingsPage.file.value(host) == "Samsung T7, non collegato", "the copy for the regia is not the choice")
        await host.model.setUsesRegia(false)
        #expect(host.refusal(of: .noCopy)?.hasPrefix("Senza la regia") == true)
    }
}
