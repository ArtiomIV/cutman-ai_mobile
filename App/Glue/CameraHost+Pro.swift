import CutmanAppModel
import CutmanCamera
import Foundation

/// ISO, shutter, focus and Kelvin by hand (T16.19): the same choice from the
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
        guard !fixed.isEmpty else { return String(localized: "Tutto automatico") }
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
                tone: .warning, title: String(localized: "Resta su Auto"),
                detail: String(localized: "La fotocamera non dà ancora i suoi valori. Riprova fra un momento.")))
    }

    /// The values of now, for the panel and for the page of the settings.
    func watchValues(_ on: Bool, for viewer: String) {
        if on { valueViewers.insert(viewer) } else { valueViewers.remove(viewer) }
        controller?.watchValues(!valueViewers.isEmpty)
    }

    // MARK: - The finger on a slider

    /// Before the first change: the picture of now is kept, for the left.
    func touch(_ control: ManualControl) {
        holding?.cancel()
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

    // MARK: - A value with one tap

    /// The usual lamps and the day, those this lens can do.
    var quickKelvins: [Double] {
        guard let range = limits?.kelvin.range else { return [] }
        return [3200, 4000, 4500, 5600, 6500].filter(range.contains)
    }

    /// Fixed at once, with the tint it has.
    func use(kelvin: Double) {
        guard let value = quickValues(.whiteBalance).first(where: { $0.text == String(Int(kelvin)) }) else { return }
        use(value, of: .whiteBalance)
    }

    /// There is no finger to leave: the picture stays split for a moment, then
    /// it is whole. A tap on another value meanwhile starts the moment again
    /// and keeps the first «Prima».
    func use(_ value: QuickValue, of control: ManualControl) {
        touch(control)
        slide(control.rawValue, value.change)
        holding = Task { [weak self, seconds = parts.compareSeconds] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.letGo() }
        }
    }

    /// Where a fixed value is, from 0 to 1, for its drawing; `nil` = «Auto».
    func position(_ control: ManualControl) -> Double? {
        guard let controller, let limits, controller.isFixed(control) else { return nil }
        let used = controller.settingsInUse ?? controller.book.current
        return switch control {
        case .iso: used.iso.value.map(limits.iso.position)
        case .shutter: used.shutter.value.map(limits.shutter.position)
        case .focus: used.focus.value.map { limits.focus.position(of: Double($0)) }
        case .whiteBalance: used.whiteBalance.value.map { limits.kelvin.position(of: $0.kelvin) }
        }
    }

    // MARK: - Words

    /// Under the slider: what is not as chosen, then what the lights will do,
    /// then what the control is for.
    func line(for control: ManualControl) -> (text: String, isWarning: Bool) {
        guard let controller else { return ("", false) }
        let lights = limits?.antiflicker
        if controller.isLimited(control) {
            let (wanted, used) = (chosenText(control), controller.text(control))
            if control == .shutter, case .mayFlicker(_, let mains)? = lights {
                return (String(localized: "Hai scelto \(wanted), qui si usa \(used): può lampeggiare con le luci a \(String(mains)) Hz."), true)
            }
            return (String(localized: "Hai scelto \(wanted), qui si usa \(used): di più non si può con questo formato."), true)
        }
        if let state = lights, let text = state.text {
            switch (control, state) {
            case (.shutter, .automatic): return (text, false)
            case (.shutter, _), (.iso, .notWithFixedISO): return (text, true)
            default: break
            }
        }
        switch control {
        case .iso: return (String(localized: "Più alto = più luce ma più grana."), false)
        case .shutter: return (String(localized: "Più breve = movimento più nitido ma meno luce."), false)
        case .focus:
            return (String(localized: "\(ScreenFormat.percent(whole: 0)) vicino, \(ScreenFormat.percent(whole: 100)) lontano."), false)
        case .whiteBalance: return (String(localized: "Fisso non cambia durante la ripresa."), false)
        }
    }

    /// What the operator asked for, whatever the camera uses.
    func chosenText(_ control: ManualControl) -> String {
        let chosen = controller?.book.current ?? CameraSettings()
        return switch control {
        case .iso: "ISO \(CameraSettings.text(iso: chosen.iso))"
        case .shutter: CameraSettings.text(shutter: chosen.shutter)
        case .focus: CameraSettings.text(focus: chosen.focus)
        case .whiteBalance: CameraSettings.text(white: chosen.whiteBalance)
        }
    }

    static func name(_ control: ManualControl) -> String {
        switch control {
        case .iso: "ISO"
        case .shutter: String(localized: "Tempo")
        case .focus: String(localized: "Fuoco")
        case .whiteBalance: "Kelvin"
        }
    }
}
