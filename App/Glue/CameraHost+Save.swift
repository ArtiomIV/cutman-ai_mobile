import CutmanCamera
import Foundation

/// The pages «Salva» and «Dove salvare»: what can be chosen now, and why not.
extension CameraHost {
    /// `nil` = it can be chosen.
    func refusal(of format: SaveFormat) -> String? {
        guard let controller else { return nil }
        if let refusal = SaveRules.refusal(format, controller.conditions) { return refusal }
        guard format == .logProRes else { return nil }
        guard case .drive = controller.storage.target else {
            return String(localized: "Si salva solo su un SSD: sceglilo prima in «Dove salvare».")
        }
        return controller.storage.drive == nil ? String(localized: "L'SSD scelto non è collegato.") : nil
    }

    func refusal(of target: SaveTarget) -> String? {
        guard let controller else { return nil }
        return SaveRules.refusal(target, for: controller.book.current.saveFormat, controller.conditions)
    }

    /// The chosen drive, as measured, for the ProRes in use.
    var driveTooSlow: String? {
        guard let controller, let active = controller.active, controller.book.current.saveFormat == .logProRes,
            let id = controller.storage.drive?.id
        else { return nil }
        return controller.storage.speeds[id]?.refusal(active.resolution, fps: active.fps)
    }
}

/// One file of the next recording, and where it goes.
struct TakeFile: Hashable {
    var name: String
    var place: String

    @MainActor
    static func next(_ host: CameraHost, _ controller: CameraController) -> [TakeFile] {
        let settings = controller.book.current
        return files(
            of: controller.nextPlan, regia: controller.conditions.regia,
            hasLUT: settings.lutID != nil && settings.lutInVideo && !controller.isLUTMissing)
    }

    /// The operator's file first.
    static func files(of plan: TakePlan, regia: RegiaUse, hasLUT: Bool) -> [TakeFile] {
        func name(_ format: SaveFormat) -> String {
            format == .standard && hasLUT
                ? String(localized: "1 file \(format.name) con il LUT") : String(localized: "1 file \(format.name)")
        }
        var files: [TakeFile] = []
        if let second = plan.second {
            let place =
                switch second.place {
                case .phone: String(localized: "Va in galleria")
                case .drive(_, let drive): String(localized: "Resta su \(drive), cartella DCIM")
                }
            files.append(TakeFile(name: name(second.format), place: place))
        }
        if plan.main != nil || plan.makesStandardAfter {
            let place =
                switch regia {
                case .notInUse: String(localized: "Va in galleria")
                case .byHand: String(localized: "Va in galleria: in regia lo mandi tu")
                case .byItself: plan.main?.galleryCopy == true
                    ? String(localized: "Va in regia, con una copia in galleria") : String(localized: "Va in regia")
                }
            files.append(TakeFile(name: name(.standard), place: place))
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
