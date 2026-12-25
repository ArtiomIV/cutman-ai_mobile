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
        _ format: SaveFormat, _ target: SaveTarget = FixtureDrive.target, regia: RegiaUse = .byItself,
        drives: [ExternalDrive] = [ssd], notWritable: Set<String> = [], access: DriveAccess = .granted
    ) -> TakePlan {
        TakePlan(
            format: format, target: target, now: SaveConditions(regia: regia, hasLog: true, hasDrives: true),
            drives: drives, notWritable: notWritable, access: access)
    }

    // MARK: - The top bar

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
        #expect(missing.drive == .init(text: "Scollegato", spoken: "SSD: scollegato", isTrouble: true))
        #expect(missing.badge == nil, "it records a Standard")
        #expect(missing.minutes == 60)
        let denied = TakeSigns(plan(.log, access: .denied), minutes: 60, space: .enough, isRoomy: false)
        #expect(denied.drive?.text == "Senza permesso")
        let readOnly = TakeSigns(
            plan(.log, notWritable: ["T7"]), driveMinutes: 5000, minutes: 60, space: .enough, isRoomy: false)
        #expect(readOnly.drive == .init(text: "Non scrivibile", spoken: "SSD: non scrivibile", isTrouble: true))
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

    @Test("«Allo stop»: every file and where it goes")
    func files() {
        func files(
            _ format: SaveFormat, _ target: SaveTarget = FixtureDrive.target, _ regia: RegiaUse = .byItself,
            drives: [ExternalDrive] = [Self.ssd], hasLUT: Bool = false
        ) -> [String] {
            TakeFile.files(of: plan(format, target, regia: regia, drives: drives), regia: regia, hasLUT: hasLUT).map { "\($0.name): \($0.place)" }
        }
        #expect(files(.log, hasLUT: true) == [
            "1 file Log: Resta su Samsung T7, cartella DCIM", "1 file Standard con il LUT: Va in regia",
        ])
        #expect(files(.standard, .gallery) == ["1 file Standard: Va in regia, con una copia in galleria"])
        #expect(files(.standard, .gallery, .notInUse) == ["1 file Standard: Va in galleria"])
        #expect(files(.log, .gallery, .notInUse) == ["1 file Log: Va in galleria"])
        #expect(files(.log, .gallery) == ["1 file Log: Va in galleria", "1 file Standard: Va in regia"])
        #expect(files(.log, drives: []) == ["1 file Standard: Va in regia"])
        // «Invio automatico» off: the same files.
        let byHand = "1 file Standard: Va in galleria: in regia lo mandi tu"
        #expect(files(.log, .gallery, .byHand) == ["1 file Log: Va in galleria", byHand])
        #expect(files(.log, FixtureDrive.target, .byHand) == ["1 file Log: Resta su Samsung T7, cartella DCIM", byHand])
        #expect(files(.log, FixtureDrive.target, .byHand, drives: []) == [byHand])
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

    private func opened(_ drives: [ExternalDrive] = [ssd], hasLog: Bool = true) async throws -> CameraHost {
        let model = Fixture.cameraReady.makeModel()
        let store = try RecordingStore(
            root: FileManager.default.temporaryDirectory.appendingPathComponent("signs-\(UUID().uuidString)"))
        let host = CameraHost(
            model: model,
            parts: CameraParts(
                makeDriver: { FixtureCamera(hasLog: hasLog, now: { Date() }) }, store: store,
                drives: try FixtureDrive(drives), saveCopy: { _ in true },
                permissions: CameraPermissions(answer: { _ in .granted }, ask: { _ in }),
                memory: InMemoryKeyValueStore(), freeSpace: { 200_000_000_000 }, battery: { nil }))
        host.scene(isActive: true, isBackground: false)
        await host.settled()
        for _ in 0..<200 where host.controller?.storage.drives.count != drives.count {
            try await Task.sleep(for: .milliseconds(25))
        }
        // The real test of the speed writes gigabytes.
        for one in drives { host.controller?.storage.pretend(DriveSpeed(bytesPerSecond: 60e6), of: one.id) }
        return host
    }

    @Test("ProRes: off without an SSD chosen and connected; with a slow one, on with the reason")
    func proRes() async throws {
        let host = try await opened()
        #expect(host.refusal(of: .log) == nil)
        #expect(host.refusal(of: .logProRes)?.contains("sceglilo prima in «Dove salvare»") == true)
        host.save(to: .drive(id: "gone", name: "Altro"))
        #expect(host.refusal(of: .logProRes) == "L'SSD scelto non è collegato.")
        host.save(to: FixtureDrive.target)
        #expect(host.refusal(of: .logProRes) == nil && host.driveTooSlow == nil)
        await host.change { $0.saveFormat = .logProRes }
        #expect(host.driveTooSlow?.hasPrefix("Troppo lento per il ProRes 4K 30") == true)
        #expect(host.refusal(of: .gallery) == "Il ProRes si salva solo su SSD.")
        #expect(SettingsPage.file.value(host) == "Log ProRes · Samsung T7")
    }

    @Test("without Log in this lens and format: off, and why")
    func noLog() async throws {
        let host = try await opened([], hasLog: false)
        #expect(host.refusal(of: .standard) == nil)
        #expect(host.refusal(of: .log) == "Non disponibile con questo obiettivo, risoluzione e FPS.")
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
