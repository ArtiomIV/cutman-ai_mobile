import CutmanCamera
import SwiftUI

/// ISO, shutter, focus, Kelvin (Q2, Q7, S9): the four, the values with one tap,
/// the slider, one line of words. As tall for each of them, whatever the line
/// says. While a finger moves one, the left of the picture stays as it was.
struct ProPanel: View {
    let host: CameraHost
    let controller: CameraController
    @State private var part = ManualSlider.Part.kelvin

    private var control: ManualControl { host.control }

    var body: some View {
        ToolPanel {
            HStack(spacing: 4) {
                ForEach(ManualControl.allCases, id: \.self) { control in
                    ProTab(host: host, controller: controller, control: control)
                }
            }
            QuickValues(host: host, controller: controller, control: control)
            HStack(spacing: 10) {
                // Its number stays also when the tab says it: without it the
                // slider would grow under the finger.
                ManualSlider(
                    host: host, controller: controller, control: control, part: control == .whiteBalance ? part : .kelvin)
                if control == .whiteBalance { tint }
            }
            .frame(minHeight: 44)
            line
        }
    }

    /// Always one line, also when there is less room: smaller, never higher.
    private var line: some View {
        let line = host.shortLine(for: control)
        return Text(verbatim: "0")
            .hidden()
            .frame(maxWidth: .infinity)
            .overlay(alignment: .leading) {
                Text(line.text)
                    .foregroundStyle(line.isWarning ? Palette.yellow : Palette.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .font(.footnote)
            .accessibilityElement(children: .ignore)
            // The whole sentence.
            .accessibilityLabel(host.line(for: control).text)
            .accessibilityAddTraits(.isStaticText)
            .accessibilityIdentifier("camera.pro.line")
    }

    private var tint: some View {
        let isOn = part == .tint
        return Button("Tinta") { part = isOn ? .kelvin : .tint }
            .buttonStyle(PanelPillStyle(isOn: isOn))
            .fixedSize()
            .accessibilityValue(isOn ? String(localized: "Aperta") : String(localized: "Chiusa"))
            .accessibilityHint("Più verde o più magenta")
            .accessibilityIdentifier("camera.pro.tint")
    }
}

/// One of the four, with its drawing and its value: yellow when it is fixed.
private struct ProTab: View {
    let host: CameraHost
    let controller: CameraController
    let control: ManualControl

    var body: some View {
        let isOpen = host.control == control
        let isLimited = controller.isLimited(control)
        Button {
            host.control = control
        } label: {
            HStack(spacing: 5) {
                icon.frame(width: 21, height: 21)
                Text(value)
                    .condensed(.body)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if isLimited { Image(systemName: "exclamationmark.triangle.fill").font(.caption2) }
            }
            .foregroundStyle(controller.isFixed(control) ? Palette.yellow : Palette.text)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(isOpen ? Palette.border : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(CameraHost.name(control))
        .accessibilityValue(controller.text(control) + (isLimited ? String(localized: ", non quello scelto") : ""))
        .accessibilityAddTraits(isOpen ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("camera.pro.\(control.rawValue)")
    }

    @ViewBuilder
    private var icon: some View {
        let position = host.position(control)
        switch control {
        case .iso: ISOIcon(position: position)
        case .shutter: ShutterIcon(position: position)
        case .focus: FocusIcon(isInFocus: controller.isFixed(.focus) || controller.isFocusLocked)
        case .whiteBalance: KelvinIcon(color: .light(kelvin: controller.settingsInUse?.whiteBalance.value?.kelvin))
        }
    }

    /// The tint has its place next to the slider.
    private var value: String {
        switch control {
        case .iso where controller.isFixed(.iso): "ISO \(controller.text(.iso))"
        case .whiteBalance:
            controller.settingsInUse?.whiteBalance.value.map {
                CameraWords.tight(CameraSettings.text(white: WhiteBalance(kelvin: $0.kelvin)))
            } ?? controller.text(control)
        default: controller.text(control)
        }
    }
}

/// «Auto»: on and off, from the value of now.
struct AutoPill: View {
    let host: CameraHost
    let controller: CameraController
    let control: ManualControl
    var fill = Palette.card

    var body: some View {
        let isAuto = !controller.isFixed(control)
        Button {
            Task { await host.setFixed(control, isAuto) }
        } label: {
            Text("Auto").frame(maxWidth: .infinity)
        }
        .buttonStyle(PanelPillStyle(isOn: isAuto, padding: 4, fill: fill))
        .accessibilityLabel("\(CameraHost.name(control)) automatico")
        .accessibilityValue(isAuto ? String(localized: "Acceso") : String(localized: "Spento"))
        .accessibilityHint(isAuto
                ? String(localized: "Tocca per fissare il valore di adesso")
                : String(localized: "Tocca per lasciarlo all'iPhone"))
        .accessibilityIdentifier("camera.pro.auto")
    }
}

/// «Auto» and the usual values, each with one tap.
struct QuickValues: View {
    let host: CameraHost
    let controller: CameraController
    let control: ManualControl

    var body: some View {
        HStack(spacing: 4) {
            AutoPill(host: host, controller: controller, control: control)
            ForEach(host.quickValues(control)) { value in
                Button {
                    host.use(value, of: control)
                } label: {
                    // On a small phone lying down the dot is over its number.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 4) { words(value) }
                        VStack(spacing: 2) { words(value) }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(PanelPillStyle(isOn: value.isOn, padding: 4))
                .accessibilityLabel(value.spoken)
                .accessibilityAddTraits(value.isOn ? .isSelected : [])
            }
        }
    }

    @ViewBuilder
    private func words(_ value: QuickValue) -> some View {
        if let dot = value.dot {
            Circle().fill(dot).frame(width: 9, height: 9)
                .overlay(Circle().strokeBorder(value.isOn ? Palette.background.opacity(0.4) : .clear))
        }
        Text(value.text).monospacedDigit()
    }
}
