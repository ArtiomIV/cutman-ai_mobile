import Foundation
import Testing

@testable import CutmanCamera

struct SaveRulesTests {
    private let all = SaveConditions(regia: .byItself, hasLog: true, hasDrives: true)
    private let byHand = SaveConditions(regia: .byHand, hasLog: true, hasDrives: true)
    private let alone = SaveConditions(regia: .notInUse, hasLog: true, hasDrives: true)
    private let drive = ExternalDrive(id: "T7", name: "Samsung T7", freeBytes: 900_000_000_000, isRecommended: true)
    private let onDrive = SaveTarget.drive(id: "T7", name: "Samsung T7")

    private func plan(
        _ format: FileFormat, _ target: SaveTarget, _ now: SaveConditions, drives: [ExternalDrive] = [],
        access: DriveAccess = .granted, mode: TakePlan.Mode = .together
    ) -> TakePlan {
        TakePlan(format: format, target: target, now: now, drives: drives, access: access, mode: mode)
    }

    @Test func whatIsAllowedWithWhat() {
        for format in FileFormat.every {
            #expect(SaveRules.refusal(format, all) == nil)
            #expect(SaveRules.refusal(onDrive, for: format, all) == nil)
            #expect((SaveRules.refusal(.noCopy, for: format, all) == nil) == (format == .standard))
            #expect((SaveRules.refusal(.gallery, for: format, all) == nil) == !format.isProRes)
            #expect(SaveRules.refusal(.noCopy, for: format, alone) != nil, "it would be nowhere")
            #expect(SaveRules.refusal(.noCopy, for: format, byHand) != nil, "he picks it in the gallery")
        }
        let old = SaveConditions(regia: .byItself, hasLog: false, hasDrives: false)
        #expect(
            FileFormat.every.filter { SaveRules.refusal($0, old) == nil }
                == FileFormat.every.filter { $0.colour == .rec709 && !$0.isProRes })
        #expect(SaveRules.refusal(onDrive, for: .standard, old) != nil)
    }

    /// Standard to the gallery or nowhere: what the app did before «Salva».
    @Test(arguments: [true, false]) func asBefore(gallery: Bool) {
        let today = plan(.standard, SaveTarget(galleryCopy: gallery), all)
        #expect(today.main == .init(galleryCopy: gallery))
        #expect(today.second == nil && today.notice == nil && !today.makesStandardAfter)
        let rates = FormatRates(nominal: 200_000_000, resolution: .uhd4K, fps: 30)
        #expect(
            today.phoneSpace(freeBytes: 50_000_000_000, rates: rates)
                == SpaceBudget(freeBytes: 50_000_000_000, bytesPerMinute: 200_000_000, galleryCopy: gallery))
    }

    @Test func theRegiaAlwaysGetsStandard() {
        for format in FileFormat.every where format != .standard {
            let both = plan(format, onDrive, all, drives: [drive])
            #expect(both.main == .init(galleryCopy: false))
            #expect(both.second == .init(format: format, place: .drive(id: "T7", name: "Samsung T7")))
            #expect(both.notice == nil)
            let single = plan(format, onDrive, alone, drives: [drive])
            #expect(single.main == nil && single.second == both.second)
        }
        let gallery = plan(.log, .gallery, all)
        #expect(gallery.main?.galleryCopy == false && gallery.second == .init(format: .log, place: .phone))
        #expect(plan(.log, .gallery, alone).main == nil)
        let standard = plan(.standard, onDrive, all, drives: [drive])
        #expect(standard.main?.galleryCopy == false && standard.second?.format == .standard)
        #expect(plan(.standard, .gallery, alone).main == .init(galleryCopy: true))
    }

    /// «Invio automatico» off changes no file: only where the Standard waits.
    @Test func theSwitchDoesNotChangeTheFiles() {
        for format in FileFormat.every {
            for target in [SaveTarget.gallery, .noCopy, onDrive] {
                for drives in [[], [drive]] {
                    let (on, off) = (
                        plan(format, target, all, drives: drives), plan(format, target, byHand, drives: drives)
                    )
                    #expect(off.main == .init(galleryCopy: true) && on.main != nil && off.second == on.second)
                }
            }
        }
        #expect(plan(.log, onDrive, byHand).notice == .driveNotReady(.missing, then: .gallery(.standard)))
        #expect(
            plan(.log, onDrive, byHand).notice?.detail == "Se registri adesso, il video va in galleria, in Standard.")
        #expect(plan(.log, .noCopy, byHand).notice == .keptInGallery)
    }

    /// P5, and the same for a full or forbidden one.
    @Test func theDriveIsNotThere() throws {
        var full = drive
        full.freeBytes = 1_000_000_000
        for (drives, access, why) in [
            ([], DriveAccess.granted, StorageNotice.Unready.missing), ([full], .granted, .full),
            ([drive], .denied, .notAllowed),
        ] {
            for format in FileFormat.every {
                let take = plan(format, onDrive, all, drives: drives, access: access)
                #expect(take.main == .init(galleryCopy: false) && take.second == nil)
                #expect(take.notice == .driveNotReady(why, then: .regia))
            }
        }
        let notice = try #require(plan(.log, onDrive, all).notice)
        #expect(notice.title == "Supporto non collegato")
        #expect(notice.detail == "Se registri adesso, il video va solo in regia, in Standard.")
        // Without the regia the video would be nowhere: the gallery.
        let saved = plan(.logProRes, onDrive, alone)
        #expect(saved.main == nil && saved.second == .init(format: .log, place: .phone))
        #expect(saved.notice?.detail == "Se registri adesso, il video va in galleria, in Log.")
        #expect(plan(.standard, onDrive, alone).main == .init(galleryCopy: true))
    }

    /// A preset may ask for what is not possible now: something is recorded
    /// all the same, and it is said.
    @Test func whatAPresetAsksAndCannotHave() {
        let noLog = SaveConditions(regia: .byItself, hasLog: false, hasDrives: true)
        #expect(plan(.log, .gallery, noLog).main == .init(galleryCopy: true))
        #expect(
            plan(.log, .gallery, noLog).notice
                == .formatChanged(from: .log, to: .standard, why: "Non disponibile con questo obiettivo, risoluzione e FPS."))
        let proRes = plan(.logProRes, .gallery, all)
        #expect(proRes.second == .init(format: .log, place: .phone))
        #expect(proRes.notice?.title == "Log ProRes non disponibile")
        #expect(
            proRes.notice?.detail
                == "Sul telefono il ProRes arriva a 1080p 30. Scendi a 1080p 30, o usa un supporto esterno. Se registri adesso, il video si salva in Log.")
        #expect(plan(.log, .noCopy, all).second == .init(format: .log, place: .phone))
        #expect(plan(.log, .noCopy, all).notice == .keptInGallery)
        #expect(plan(.standard, .noCopy, alone).main == .init(galleryCopy: true))
        for format in FileFormat.every {
            for target in [SaveTarget.gallery, .noCopy, onDrive] {
                for now in [all, byHand, alone, noLog] {
                    for drives in [[], [drive]] {
                        let take = plan(format, target, now, drives: drives)
                        #expect(take.main != nil || take.second != nil)
                        #expect(now.regia == .notInUse || take.main != nil)
                        #expect(take.second?.format.isProRes != true || take.second?.isOnDrive == true)
                    }
                }
            }
        }
    }

    @Test func theStandardAfterTheStop() {
        let after = plan(.log, onDrive, all, drives: [drive], mode: .standardAfter)
        #expect(after.main == nil && after.second?.format == .log && after.makesStandardAfter)
        // Only when a Log is written with it.
        #expect(plan(.standard, onDrive, all, drives: [drive], mode: .standardAfter).main != nil)
        #expect(!plan(.log, onDrive, alone, drives: [drive], mode: .standardAfter).makesStandardAfter)
        #expect(!plan(.log, onDrive, all, mode: .standardAfter).makesStandardAfter, "no drive: live, as always")
    }

    @Test func theSpaceOfBothFiles() throws {
        let rates = FormatRates(nominal: 200, measured: [.log: 300], resolution: .uhd4K, fps: 30)
        func phone(_ plan: TakePlan) -> [Int64] {
            let budget = plan.phoneSpace(freeBytes: 0, rates: rates)
            return [budget.writtenPerMinute, budget.neededLaterPerMinute]
        }
        #expect(phone(plan(.log, .gallery, all)) == [500, 500])
        #expect(phone(plan(.log, onDrive, all, drives: [drive])) == [200, 200])
        #expect(phone(plan(.log, .gallery, byHand)) == [500, 700], "the Standard has a copy in the gallery too")
        #expect(phone(plan(.log, onDrive, alone, drives: [drive])) == [0, 0])
        #expect(phone(plan(.log, onDrive, all, drives: [drive], mode: .standardAfter)) == [0, 400])
        #expect(plan(.log, onDrive, alone, drives: [drive]).phoneSpace(freeBytes: 1, rates: rates).level() == .enough)
        let proRes = plan(.logProRes, onDrive, all, drives: [drive])
        let minutes = try #require(proRes.driveSpace(of: drive, rates: rates)).minutesLeft()
        #expect((130...140).contains(minutes), "about 2 hours in 900 GB: \(minutes)")
        #expect(plan(.log, .gallery, all).driveSpace(of: drive, rates: rates) == nil)
    }

    @Test func whatIsRememberedOfThePlace() throws {
        for target in [onDrive, .gallery, .noCopy] {
            #expect(try JSONDecoder().decode(SaveTarget.self, from: JSONEncoder().encode(target)) == target)
        }
    }

    /// Written on 24/12, before «Salva».
    @Test func anOldPresetIsStandard() throws {
        let old = """
            {"antiflicker":true,"focus":{"auto":{}},"iso":{"fixed":{"_0":400}},"lutInVideo":true,"lutIntensity":1,
            "resolution":"uhd4K","shutter":{"auto":{}},"stabilization":"standard","wantedFPS":60,
            "whiteBalance":{"auto":{}}}
            """
        var settings = try JSONDecoder().decode(CameraSettings.self, from: Data(old.utf8))
        #expect(settings.saveFormat == .standard && settings.iso == .fixed(400) && settings.wantedFPS == 60)
        settings.saveFormat = .logProRes
        #expect(try JSONDecoder().decode(CameraSettings.self, from: JSONEncoder().encode(settings)) == settings)
        let strange = old.replacingOccurrences(of: "\"antiflicker\"", with: "\"saveFormat\":\"raw\",\"antiflicker\"")
        #expect(try JSONDecoder().decode(CameraSettings.self, from: Data(strange.utf8)).saveFormat == .standard)
    }

    // MARK: - ProRes on the phone, and the rest of T16.42

    private func phone(
        _ resolution: VideoResolution, _ fps: Int, isLarge: Bool, hasRoom: Bool = true, regia: RegiaUse = .byItself
    ) -> SaveConditions {
        SaveConditions(
            regia: regia, hasDrives: true, resolution: resolution, fps: fps,
            phone: PhoneStorage(isLarge: isLarge, hasRoomForProRes: hasRoom))
    }

    /// support.apple.com/109041.
    @Test func whatApplesPageAllowsOnThePhone() {
        for (resolution, fps, small, large) in [
            (VideoResolution.hd1080, 25, true, true), (.hd1080, 30, true, true), (.hd1080, 50, false, true),
            (.hd1080, 60, false, true), (.hd1080, 120, false, false), (.uhd4K, 25, false, true), (.uhd4K, 30, false, true),
            (.uhd4K, 50, false, false), (.uhd4K, 60, false, false), (.uhd4K, 120, false, false),
        ] {
            for (isLarge, isAllowed) in [(false, small), (true, large)] {
                let now = phone(resolution, fps, isLarge: isLarge)
                let take = plan(.logProRes, .gallery, now)
                #expect(take.second == .init(format: isAllowed ? .logProRes : .log, place: .phone), "\(resolution) \(fps) \(isLarge)")
                #expect((take.notice == nil) == isAllowed && take.main != nil && take.hasProResOnPhone == isAllowed)
                #expect(SaveRules.refusal(.logProRes, now) == nil, "a drive takes it")
                #expect((SaveRules.refusal(.gallery, for: .logProRes, now) == nil) == isAllowed)
                var noDrives = now
                noDrives.hasDrives = false
                let why = SaveRules.refusal(.logProRes, noDrives)
                #expect((why == nil) == isAllowed && why?.contains("supporto") != true)
            }
        }
        let full = phone(.uhd4K, 30, isLarge: true, hasRoom: false)
        #expect(SaveRules.refusal(.gallery, for: .logProRes, full)?.contains("un decimo") == true)
        #expect(plan(.logProRes, .gallery, full).second?.format == .log)
        #expect(!PhoneStorage(totalBytes: 127_900_000_000, freeBytes: 100_000_000_000).isLarge)
        let mine = PhoneStorage(totalBytes: 255_800_000_000, freeBytes: 25_500_000_000)
        #expect(mine.isLarge && !mine.hasRoomForProRes)
        #expect(PhoneStorage(totalBytes: 255_800_000_000, freeBytes: 25_600_000_000).hasRoomForProRes)
    }

    /// The drive is away and there is no regia: on the phone, as it was
    /// chosen when the phone can.
    @Test func proResWithoutItsDrive() {
        let take = plan(.logProRes, onDrive, phone(.uhd4K, 30, isLarge: true, regia: .notInUse))
        #expect(take.second == .init(format: .logProRes, place: .phone) && take.main == nil)
        #expect(take.notice == .driveNotReady(.missing, then: .gallery(.logProRes)))
        let small = plan(.logProRes, onDrive, phone(.uhd4K, 30, isLarge: false, regia: .notInUse))
        #expect(small.notice == .driveNotReady(.missing, then: .gallery(.log)))
    }

    /// The same colours in HEVC, never a silent change.
    @Test func whatIsRecordedInThePlaceOfProRes() {
        let expected: [VideoColour: FileFormat] = [.rec709: .standard, .hdr: .hdr, .log: .log]
        for colour in VideoColour.allCases {
            let take = plan(FileFormat(.proRes(.lt), colour), .gallery, all)
            #expect((take.second?.format ?? .standard) == expected[colour] && take.main != nil && take.notice != nil)
        }
    }

    /// 220 MB a second for 4K 60, 440 for 4K 120; below, only a warning.
    @Test func aDriveTooSlowForTheRate() {
        func plan(_ fps: Int, _ speed: Double?) -> TakePlan {
            TakePlan(
                format: .logProRes, target: onDrive, now: phone(.uhd4K, fps, isLarge: true), drives: [drive],
                speeds: speed.map { ["T7": DriveSpeed(bytesPerSecond: $0)] } ?? [:])
        }
        for (fps, speed, isTaken) in [
            (60, 230e6, true), (60, 200e6, false), (120, 450e6, true), (120, 430e6, false), (30, 40e6, true),
        ] {
            let take = plan(fps, speed)
            #expect(take.second == .init(format: isTaken ? .logProRes : .log, place: .drive(id: "T7", name: "Samsung T7")))
            #expect((take.notice == nil) == isTaken && take.main != nil, "\(fps) \(speed)")
        }
        #expect(plan(60, 200e6).notice?.detail.hasSuffix("il video si salva in Log.") == true)
        #expect(plan(60, nil).second?.format == .logProRes, "not measured yet")
    }

    @Test func whatThisIPhoneDoesNotWrite() {
        var now = all
        now.codecs = [.hevc]
        #expect(plan(.h264, .gallery, now).main == .init(galleryCopy: true) && plan(.h264, .gallery, now).second == nil)
        #expect(SaveRules.refusal(CodecFamily.h264, now) == "Questo iPhone non registra in H.264 a 4K 30. Usa HEVC.")
        #expect(plan(.logProRes, onDrive, now, drives: [drive]).second?.format == .log)
        now.colours = [.rec709]
        #expect(plan(.logProRes, onDrive, now, drives: [drive]).second?.format == .standard)
        #expect(SaveRules.refusal(CodecFamily.hevc, now) == nil && SaveRules.refusal(VideoColour.rec709, now) == nil)
        #expect(SaveRules.refusal(VideoColour.hdr, now) != nil)
    }

    /// Never one rate for another.
    @Test func theWeightOfEveryFormat() {
        let rates = FormatRates(nominal: 200_000_000, resolution: .uhd4K, fps: 30)
        #expect(rates[.standard] == 200_000_000 && rates[.log] == 400_000_000 && rates[.hdr] == 400_000_000)
        #expect(rates[FileFormat(.hevc, .rec709, megabits: 60)] == 450_000_000 && rates[.h264] == 225_000_000)
        #expect(ProResKind.allCases.map { rates[FileFormat(.proRes($0), .hdr)] / 1_000_000 } == [1365, 3075, 4417, 6630])
        let custom = FileFormat(.hevc, .log, megabits: 60)
        let measured = FormatRates(
            nominal: 200_000_000, measured: [custom: 300_000_000, .log: 350_000_000, .logProRes: 5_000_000_000],
            resolution: .uhd4K, fps: 30)
        #expect(measured[custom] == 450_000_000, "what is asked: a still picture weighs less")
        #expect(measured[.log] == 350_000_000 && measured[.logProRes] == 5_000_000_000)
        #expect(measured[FileFormat(.proRes(.hq), .hdr)] == 6_630_000_000 && measured[.standard] == 200_000_000)
        let heavy = FormatRates(nominal: 200_000_000, measured: [custom: 600_000_000], resolution: .uhd4K, fps: 30)
        #expect(heavy[custom] == 600_000_000, "an encoder that goes over it")
    }
}
