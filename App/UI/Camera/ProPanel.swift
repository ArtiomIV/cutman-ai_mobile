import CutmanCamera
import SwiftUI

/// ISO, shutter, focus, Kelvin (O3, O10). While a finger moves one, the left
/// of the picture stays as it was.
struct ProPanel: View {
    let host: CameraHost
    let controller: CameraController
    let isLandscape: Bool
    /// A small phone lying down: next to the values of the Kelvin there is no
    /// room to repeat the number, which is in its button above.
    var isNarrow = false
    @State private var part = ManualSlider.Part.kelvin

    private var control: ManualControl { host.control }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ForEach(ManualControl.allCases, id: \.self, content: tab)
                CloseButton(identifier: "camera.pro.close") { host.panel = nil }
            }
            if control == .whiteBalance {
                kelvin
            } else if isLandscape {
                HStack(spacing: 12) {
                    auto
                    ManualSlider(host: host, controller: controller, control: control)
                    line.frame(maxWidth: 210)
                }
            } else {
                HStack(spacing: 12) {
                    auto
                    ManualSlider(host: host, controller: controller, control: control)
                }
                line
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(Palette.background.opacity(0.88), in: Rectangle())
    }

    /// The values with one tap, then the slider; the tint takes its place. As
    /// tall as the other controls: nothing moves.
    @ViewBuilder
    private var kelvin: some View {
        let slider = ManualSlider(
            host: host, controller: controller, control: .whiteBalance, part: part,
            showsValue: !(isLandscape && isNarrow && part == .kelvin))
        if isLandscape {
            HStack(spacing: 8) {
                auto
                if !isNarrow || part == .kelvin { quick(isNarrow ? .narrow : .words) }
                slider
                tint
            }
        } else {
            HStack(spacing: 8) {
                auto
                quick(.equal)
            }
            HStack(spacing: 8) {
                slider
                tint
            }
        }
    }

    private func quick(_ width: Segments<Double>.Width) -> some View {
        Segments(
            choices: host.quickKelvins.map { .init(value: $0, title: "\(Int($0))", spoken: "\(Int($0)) kelvin") },
            selected: controller.settingsInUse?.whiteBalance.value?.kelvin, width: width
        ) { host.use(kelvin: $0) }
    }

    private var tint: some View {
        let isOn = part == .tint
        return Button("Tinta") { part = isOn ? .kelvin : .tint }
            .buttonStyle(PanelPillStyle(isOn: isOn))
            .fixedSize()
            .accessibilityValue(isOn ? "Aperta" : "Chiusa")
            .accessibilityHint("Più verde o più magenta")
            .accessibilityIdentifier("camera.pro.tint")
    }

    private func tab(_ control: ManualControl) -> some View {
        let isOpen = self.control == control
        let isFixed = controller.isFixed(control)
        let name = CameraHost.name(control)
        return Button {
            host.control = control
        } label: {
            VStack(spacing: 1) {
                HStack(spacing: 3) {
                    Text(name).font(.caption)
                    if controller.isLimited(control) { Image(systemName: "exclamationmark.triangle.fill").font(.caption2) }
                }
                Text(tabText(control))
                    .font(.subheadline.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(isFixed ? Palette.yellow : Palette.text)
                    .minimumScaleFactor(0.7)
            }
            .lineLimit(1)
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: 48)
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(isOpen ? Palette.yellow : Palette.strongBorder))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(controller.text(control) + (controller.isLimited(control) ? ", non quello scelto" : ""))
        .accessibilityAddTraits(isOpen ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("camera.pro.\(control.rawValue)")
    }

    /// The tint has its place next to the slider.
    private func tabText(_ control: ManualControl) -> String {
        if control == .whiteBalance, let white = controller.settingsInUse?.whiteBalance.value {
            return CameraSettings.text(white: WhiteBalance(kelvin: white.kelvin))
        }
        return controller.text(control)
    }

    private var auto: some View {
        let isAuto = !controller.isFixed(control)
        return Button("Auto") { Task { await host.setFixed(control, isAuto) } }
            .buttonStyle(PanelPillStyle(isOn: isAuto))
            .fixedSize()
            .accessibilityLabel("\(CameraHost.name(control)) automatico")
            .accessibilityValue(isAuto ? "Acceso" : "Spento")
            .accessibilityHint(isAuto ? "Tocca per fissare il valore di adesso" : "Tocca per lasciarlo all'iPhone")
            .accessibilityIdentifier("camera.pro.auto")
    }

    private var line: some View {
        let line = host.line(for: control)
        return Text(line.text)
            .font(.footnote)
            .foregroundStyle(line.isWarning ? Palette.yellow : Palette.text)
            .lineLimit(isLandscape ? 3 : 2)
            .minimumScaleFactor(0.75)
            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44, alignment: .leading)
            .accessibilityIdentifier("camera.pro.line")
    }
}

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
                Text(text)
                    .font(.footnote.monospaced().weight(.semibold))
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
            one(Double(stops.firstIndex(of: now) ?? 0), range: 0...Double(max(1, stops.count - 1)), step: 1) { x in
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
                    host.slide("white") {
                        let tint = $0.whiteBalance.value?.tint ?? limits.tint.rounded(white.tint)
                        $0.whiteBalance = .fixed(WhiteBalance(kelvin: limits.kelvin.value(at: x), tint: tint))
                    }
                }
            case .tint:
                one(limits.tint.position(of: white.tint)) { x in
                    host.slide("white") {
                        let kelvin = $0.whiteBalance.value?.kelvin ?? limits.kelvin.rounded(white.kelvin)
                        $0.whiteBalance = .fixed(WhiteBalance(kelvin: kelvin, tint: limits.tint.value(at: x)))
                    }
                }
            }
        }
    }

    private func one(
        _ value: Double, range: ClosedRange<Double> = 0...1, step: Double = 0.05, moved: @escaping (Double) -> Void
    ) -> some View {
        let name = control == .whiteBalance && part == .tint ? "Tinta" : CameraHost.name(control)
        return ValueSlider(
            name: name, value: value, range: range, step: step,
            text: controller.isFixed(control) ? text : "Automatico, adesso \(text)", touched: { host.touch(control) },
            moved: moved, left: { host.letGo() }
        )
        .accessibilityIdentifier("camera.slider.\(control.rawValue)")
        // Another control: not the finger's place on the one before.
        .id("\(control) \(part)")
    }
}
