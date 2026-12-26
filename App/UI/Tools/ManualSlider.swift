import CutmanCamera
import SwiftUI

/// The slider of a control with its value: of now under «Auto», and moving it
/// fixes it. The same in the PRO panel and in the settings.
struct ManualSlider: View {
    enum Part: Hashable {
        case kelvin, tint
    }

    let host: CameraHost
    let controller: CameraController
    let control: ManualControl
    var part = Part.kelvin
    /// Its number, at the end.
    var showsValue = true

    var body: some View {
        HStack(spacing: 10) {
            if let limits = host.limits {
                slider(limits)
            } else {
                Spacer(minLength: 0)
            }
            if showsValue {
                Text(CameraWords.tight(text))
                    .condensed(.body)
                    .monospacedDigit()
                    .foregroundStyle(controller.isFixed(control) ? Palette.yellow : Palette.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: 58, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        }
    }

    private var white: WhiteBalance {
        controller.book.current.whiteBalance.value ?? controller.live.readout?.white ?? WhiteBalance(kelvin: 5000)
    }

    private var text: String {
        let live = controller.live.readout
        if control == .whiteBalance {
            guard controller.isFixed(control) || live != nil else { return "–" }
            return part == .kelvin
                ? CameraSettings.text(white: WhiteBalance(kelvin: white.kelvin))
                : CameraSettings.signed(Int(white.tint.rounded()))
        }
        return controller.isFixed(control) ? controller.text(control) : controller.live.text(control)
    }

    @ViewBuilder
    private func slider(_ limits: ManualLimits) -> some View {
        let used = controller.settingsInUse ?? controller.book.current
        let live = controller.live.readout
        switch control {
        case .iso:
            one(limits.iso.position(of: used.iso.value ?? live?.iso ?? limits.iso.range.lowerBound)) { x in
                host.slide("iso") { $0.iso = .fixed(limits.iso.value(at: x)) }
            }
        case .shutter:
            let stops = limits.shutter.stops
            let now = limits.shutter.nearest(to: used.shutter.value ?? live?.shutter ?? stops[0])
            // One only: it can be fixed with «Auto», not moved.
            one(Double(stops.firstIndex(of: now) ?? 0), range: 0...Double(max(1, stops.count - 1)), step: 1, marks: limits.safeShutterMarks) { x in
                let stop = stops[min(max(Int(x.rounded()), 0), stops.count - 1)]
                host.slide("shutter") { $0.shutter = .fixed(stop) }
            }
            .disabled(stops.count < 2)
            .opacity(stops.count < 2 ? 0.4 : 1)
        case .focus:
            one(limits.focus.position(of: Double(used.focus.value ?? live?.lensPosition ?? 0.5))) { x in
                host.slide("focus") { $0.focus = .fixed(Float(limits.focus.value(at: x))) }
            }
        case .whiteBalance:
            let white = white
            switch part {
            case .kelvin:
                one(limits.kelvin.position(of: white.kelvin), step: 0.02) { x in
                    host.slide(control.rawValue) {
                        let tint = $0.whiteBalance.value?.tint ?? limits.tint.rounded(white.tint)
                        $0.whiteBalance = .fixed(WhiteBalance(kelvin: limits.kelvin.value(at: x), tint: tint))
                    }
                }
            case .tint:
                one(limits.tint.position(of: white.tint)) { x in
                    host.slide(control.rawValue) {
                        let kelvin = $0.whiteBalance.value?.kelvin ?? limits.kelvin.rounded(white.kelvin)
                        $0.whiteBalance = .fixed(WhiteBalance(kelvin: kelvin, tint: limits.tint.value(at: x)))
                    }
                }
            }
        }
    }

    private func one(
        _ value: Double, range: ClosedRange<Double> = 0...1, step: Double = 0.05, marks: [Double] = [],
        moved: @escaping (Double) -> Void
    ) -> some View {
        let name = control == .whiteBalance && part == .tint ? String(localized: "Tinta") : CameraHost.name(control)
        return ValueSlider(
            name: name, value: value, range: range, step: step, track: control == .whiteBalance && part == .kelvin ? .light : .level,
            marks: marks,
            text: controller.isFixed(control)
                ? text : String(localized: "Automatico, adesso \(text)"), touched: { host.touch(control) },
            moved: moved, left: { host.letGo() }
        )
        .accessibilityIdentifier("camera.slider.\(control.rawValue)")
        // Another control: not the finger's place on the one before.
        .id("\(control) \(part)")
    }
}
