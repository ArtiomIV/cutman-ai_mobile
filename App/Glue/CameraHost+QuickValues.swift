import CutmanCamera
import SwiftUI

/// A value of the PRO panel with one tap.
struct QuickValue: Identifiable {
    let text: String
    /// To VoiceOver, with the name of its control.
    let spoken: String
    let isOn: Bool
    /// The light of a lamp, or the sign of a shutter that does not flicker.
    var dot: Color?
    let change: (inout CameraSettings) -> Void

    var id: String { text }
}

extension CameraHost {
    /// After «Auto», in the order of the slider under them.
    func quickValues(_ control: ManualControl) -> [QuickValue] {
        guard let controller, let limits else { return [] }
        let used = controller.settingsInUse ?? controller.book.current
        let name = Self.name(control)
        switch control {
        case .iso:
            return [Float(100), 400, 800, 1600, 3200].filter(limits.iso.range.contains).map { iso in
                let text = CameraSettings.text(iso: .fixed(iso))
                return QuickValue(text: text, spoken: "\(name) \(text)", isOn: used.iso.value.map { abs($0 - iso) < 0.5 } ?? false) {
                    $0.iso = .fixed(iso)
                }
            }
        case .shutter:
            return limits.quickShutters.map { shutter in
                let spoken = "\(name) \(shutter.text)"
                return QuickValue(
                    text: shutter.text,
                    // The dot, in words.
                    spoken: shutter.isSafe ? String(localized: "\(spoken), non lampeggia") : spoken,
                    isOn: used.shutter.value.map { abs($0 / shutter.seconds - 1) < 0.02 } ?? false,
                    dot: shutter.isSafe ? Palette.green : nil
                ) { $0.shutter = .fixed(shutter.seconds) }
            }
        case .focus:
            return Self.quickFocuses.map { text, lens in
                QuickValue(text: text, spoken: "\(name) \(text)", isOn: used.focus.value.map { abs($0 - lens) < 0.005 } ?? false) {
                    $0.focus = .fixed(lens)
                }
            }
        case .whiteBalance:
            let tint = limits.tint.rounded(controller.live.readout?.white.tint ?? 0)
            return quickKelvins.map { kelvin in
                let text = String(Int(kelvin))
                return QuickValue(
                    text: text, spoken: String(localized: "\(text) kelvin"), isOn: used.whiteBalance.value?.kelvin == kelvin,
                    dot: .light(kelvin: kelvin)
                ) { $0.whiteBalance = .fixed(WhiteBalance(kelvin: kelvin, tint: $0.whiteBalance.value?.tint ?? tint)) }
            }
        }
    }

    /// Positions of the lens, from near to far.
    private static var quickFocuses: [(text: String, lens: Float)] {
        [(String(localized: "Vicino"), 0.1), (String(localized: "Medio"), 0.5), (String(localized: "Lontano"), 0.95)]
    }

    /// `line(for:)` in the one line the PRO panel has.
    func shortLine(for control: ManualControl) -> (text: String, isWarning: Bool) {
        let line = line(for: control)
        guard let controller, line.isWarning else { return line }
        if controller.isLimited(control) {
            // What the lights will do counts more than what was asked for.
            if control == .shutter, case .mayFlicker(_, let mains)? = limits?.antiflicker {
                return (String(localized: "Si usa \(controller.text(control)): può lampeggiare con le luci a \(String(mains)) Hz"), true)
            }
            return (String(localized: "Hai scelto \(chosenText(control)), qui si usa \(controller.text(control))"), true)
        }
        switch limits?.antiflicker {
        case .tooFast(let fps): return (String(localized: "A \(String(fps)) fps le luci possono lampeggiare"), true)
        case .notWithFixedISO: return (String(localized: "ISO fisso e tempo Auto: le luci possono lampeggiare"), true)
        default: return line
        }
    }
}
