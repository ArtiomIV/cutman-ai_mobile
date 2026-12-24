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
        _ format: SaveFormat, _ target: SaveTarget, _ now: SaveConditions, drives: [ExternalDrive] = [],
        access: DriveAccess = .granted, mode: TakePlan.Mode = .together
    ) -> TakePlan {
        TakePlan(format: format, target: target, now: now, drives: drives, access: access, mode: mode)
    }

    @Test func whatIsAllowedWithWhat() {
        for format in SaveFormat.allCases {
            #expect(SaveRules.refusal(format, all) == nil)
            #expect(SaveRules.refusal(onDrive, for: format, all) == nil)
            #expect((SaveRules.refusal(.noCopy, for: format, all) == nil) == (format == .standard))
            #expect((SaveRules.refusal(.gallery, for: format, all) == nil) == (format != .logProRes))
            #expect(SaveRules.refusal(.noCopy, for: format, alone) != nil, "it would be nowhere")
            #expect(SaveRules.refusal(.noCopy, for: format, byHand) != nil, "he picks it in the gallery")
        }
        let old = SaveConditions(regia: .byItself, hasLog: false, hasDrives: false)
        #expect(SaveFormat.allCases.filter { SaveRules.refusal($0, old) == nil } == [.standard])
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
        for format in [SaveFormat.log, .logProRes] {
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
        for format in SaveFormat.allCases {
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
            for format in SaveFormat.allCases {
                let take = plan(format, onDrive, all, drives: drives, access: access)
                #expect(take.main == .init(galleryCopy: false) && take.second == nil)
                #expect(take.notice == .driveNotReady(why, then: .regia))
            }
        }
        let notice = try #require(plan(.log, onDrive, all).notice)
        #expect(notice.title == "SSD non collegato")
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
        #expect(plan(.log, .gallery, noLog).notice == .formatChanged(from: .log, to: .standard))
        let proRes = plan(.logProRes, .gallery, all)
        #expect(proRes.second == .init(format: .log, place: .phone))
        #expect(proRes.notice == .formatChanged(from: .logProRes, to: .log))
        #expect(plan(.log, .noCopy, all).second == .init(format: .log, place: .phone))
        #expect(plan(.log, .noCopy, all).notice == .keptInGallery)
        #expect(plan(.standard, .noCopy, alone).main == .init(galleryCopy: true))
        for format in SaveFormat.allCases {
            for target in [SaveTarget.gallery, .noCopy, onDrive] {
                for now in [all, byHand, alone, noLog] {
                    for drives in [[], [drive]] {
                        let take = plan(format, target, now, drives: drives)
                        #expect(take.main != nil || take.second != nil)
                        #expect(now.regia == .notInUse || take.main != nil)
                        #expect(take.second?.format != .logProRes || take.second?.isOnDrive == true)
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
        let rates = FormatRates(nominal: 200, log: 300, resolution: .uhd4K, fps: 30)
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
}
