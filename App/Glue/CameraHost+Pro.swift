import CutmanCamera
import Foundation

/// ISO, shutter, focus and white by hand (T16.19): the same choice from the
/// PRO panel and from the settings. The rules are in CutmanCamera.
extension CameraHost {
    /// The yellow of the pill: something is not left to iOS.
    var isAnythingFixed: Bool {
        guard let controller else { return false }
        return ManualControl.allCases.contains(where: controller.isFixed)
    }

    /// «ISO 640, Fuoco 45 %»: the pill, to VoiceOver.
    var fixedText: String {
        guard let controller else { return "" }
        let fixed = ManualControl.allCases.filter(controller.isFixed)
        guard !fixed.isEmpty else { return "Tutto automatico" }
        return fixed.map { "\(Self.name($0)) \(controller.text($0))" }.joined(separator: ", ")
    }

    /// The sliders; with the camera closed, those of the format it will open.
    var limits: ManualLimits? {
        guard let controller else { return nil }
        if let limits = controller.manualLimits { return limits }
        let settings = controller.book.current
        guard
            let fps = controller.capabilities.resolve(
                wanted: settings.wantedFPS, lens: controller.lensID, resolution: settings.resolution)?.fps,
            let format = controller.capabilities.format(lens: controller.lensID, resolution: settings.resolution, fps: fps)
        else { return nil }
        return ManualLimits(settings: settings, format: format, fps: fps)
    }

    /// «Auto» and «Fisso», from the value of now.
    func setFixed(_ control: ManualControl, _ on: Bool) async {
        guard let controller, on != controller.isFixed(control) else { return }
        guard on else {
            if await !controller.release(control) { showRefusal() }
            return
        }
        if await controller.fix(control) { return }
        if control == .iso, controller.state == .off, let limits {
            // Nobody knows what the light will be: a middle value, to slide.
            return await change { $0.iso = .fixed(limits.iso.rounded(640)) }
        }
        if controller.refusal != nil { return showRefusal() }
        answer(
            CameraNotice(
                tone: .warning, title: "Resta su Auto",
                detail: "La fotocamera non dà ancora i suoi valori. Riprova fra un momento."))
    }

    /// The values of now, for the panel and for the page of the settings.
    func watchValues(_ on: Bool, for viewer: String) {
        if on { valueViewers.insert(viewer) } else { valueViewers.remove(viewer) }
        controller?.watchValues(!valueViewers.isEmpty)
    }

    // MARK: - The finger on a slider

    /// Before the first change: the picture of now is kept, on the left.
    func touch(_ control: ManualControl) {
        let previous = touching
        touching = Task {
            await previous?.value
            await controller?.beginAdjusting(control)
        }
    }

    /// The finger left it: whole again, once the last value is in.
    func letGo() {
        let previous = touching
        let last = sliding
        touching = Task {
            await previous?.value
            await last?.value
            controller?.endAdjusting()
        }
    }

    // MARK: - Words

    /// Under the slider: what is not as chosen, then what the lights will do,
    /// then what the control is for.
    func line(for control: ManualControl) -> (text: String, isWarning: Bool) {
        guard let controller else { return ("", false) }
        let chosen = controller.book.current
        if controller.isLimited(control) {
            let wanted =
                switch control {
                case .iso: "ISO \(CameraSettings.text(iso: chosen.iso))"
                case .shutter: CameraSettings.text(shutter: chosen.shutter)
                case .focus: CameraSettings.text(focus: chosen.focus)
                case .whiteBalance: CameraSettings.text(white: chosen.whiteBalance)
                }
            return ("Hai scelto \(wanted), qui si usa \(controller.text(control)): di più non si può con questo formato.", true)
        }
        if let state = limits?.antiflicker, let text = state.text {
            switch (control, state) {
            case (.shutter, .limits): return (text, false)
            case (.shutter, _), (.iso, .notWithFixedISO): return (text, true)
            default: break
            }
        }
        switch control {
        case .iso: return ("Più alto = più luce ma più grana.", false)
        case .shutter: return ("Più breve = movimento più nitido ma meno luce.", false)
        case .focus: return ("0 % vicino, 100 % lontano.", false)
        case .whiteBalance: return ("Fisso non cambia durante la ripresa.", false)
        }
    }

    static func name(_ control: ManualControl) -> String {
        switch control {
        case .iso: "ISO"
        case .shutter: "Tempo"
        case .focus: "Fuoco"
        case .whiteBalance: "Bianco"
        }
    }
}
