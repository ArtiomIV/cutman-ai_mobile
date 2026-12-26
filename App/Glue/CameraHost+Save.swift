import CutmanCamera
import Foundation

/// The pages «Formato» and «File»: what can be chosen now, and why not.
extension CameraHost {
    /// `nil` = it can be chosen.
    func refusal(of format: FileFormat) -> String? {
        guard let controller else { return nil }
        let now = controller.conditions
        if let refusal = SaveRules.refusal(format, now) { return refusal }
        // On a drive that is away too: it may come back before the take.
        return controller.storage.target.driveID == nil ? SaveRules.refusal(.gallery, for: format, now) : nil
    }

    func refusal(of target: SaveTarget) -> String? {
        guard let controller else { return nil }
        return SaveRules.refusal(target, for: controller.book.current.fileFormat, controller.conditions)
    }

    /// The chosen drive, as measured, for the ProRes in use.
    var driveTooSlow: String? {
        guard let controller, let active = controller.active, let id = controller.storage.drive?.id,
            case .proRes(let kind) = controller.book.current.fileFormat.codec
        else { return nil }
        return controller.storage.speeds[id]?.refusal(kind, active.resolution, fps: active.fps)
    }
}

/// One file of the next recording, where it goes and what a minute weighs.
struct TakeFile: Hashable {
    var name: String
    var place: String
    var weight: String

    @MainActor
    static func next(_ host: CameraHost, _ controller: CameraController) -> [TakeFile] {
        let settings = controller.book.current
        let hasLUT = settings.lutID != nil && settings.lutInVideo && !controller.isLUTMissing
        return files(
            of: controller.nextPlan, regia: controller.conditions.regia,
            lut: hasLUT ? controller.lutName(settings.lutID) : nil, rates: controller.rates)
    }

    /// The Standard first. The same video in two places is said once.
    /// - Parameter lut: the one that goes into the videos.
    static func files(of plan: TakePlan, regia: RegiaUse, lut: String?, rates: FormatRates) -> [TakeFile] {
        var files: [TakeFile] = []
        func add(_ format: FileFormat, _ place: String) {
            let place =
                if format.isOriginal {
                    place
                } else if let lut {
                    String(localized: "\(place), con il LUT \(lut)")
                } else {
                    String(localized: "\(place), senza LUT")
                }
            files.append(
                TakeFile(
                    name: String(localized: "File \(String(files.count + 1)) · \(format.parts)"), place: place,
                    weight: CameraWords.weight(rates[format])))
        }
        let hasStandard = plan.main != nil || plan.makesStandardAfter
        let isTwice = hasStandard && plan.second?.format == .standard
        if hasStandard {
            let place =
                switch regia {
                case .notInUse: String(localized: "In galleria")
                case .byHand: isTwice
                    ? String(localized: "In galleria e sul supporto, alla regia lo mandi tu")
                    : String(localized: "In galleria, alla regia lo mandi tu")
                case .byItself:
                    if isTwice {
                        String(localized: "Alla regia e sul supporto")
                    } else if plan.main?.galleryCopy == true {
                        String(localized: "Alla regia e in galleria")
                    } else {
                        plan.second == nil ? String(localized: "Solo alla regia") : String(localized: "Alla regia, leggero")
                    }
                }
            add(.standard, place)
        }
        if let second = plan.second, !isTwice {
            let place =
                switch (hasStandard, second.isOnDrive) {
                case (true, true): String(localized: "Solo a te, sul supporto")
                case (true, false): String(localized: "Solo a te, in galleria")
                case (false, true): String(localized: "Sul supporto")
                case (false, false): String(localized: "In galleria")
                }
            add(second.format, place)
        }
        return files
    }
}

extension CameraWords {
    /// Where the next video stays, in a word.
    @MainActor
    static func place(_ controller: CameraController) -> String {
        if case .drive(_, let name) = controller.storage.target {
            guard let drive = controller.storage.drive else { return String(localized: "\(name), non collegato") }
            return controller.storage.notWritable[drive.id] == nil ? name : String(localized: "\(name), non scrivibile")
        }
        return controller.copiesToGallery ? String(localized: "Galleria") : String(localized: "Solo regia")
    }
}
