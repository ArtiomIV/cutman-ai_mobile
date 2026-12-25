import CutmanCamera
import SwiftUI

/// ISO, shutter, focus, Kelvin (Q2, Q7, Q20). While a finger moves one, the
/// left of the picture stays as it was.
struct ProPanel: View {
    let host: CameraHost
    let controller: CameraController
    @State private var part = ManualSlider.Part.kelvin

    private var control: ManualControl { host.control }

    var body: some View {
        ToolPanel {
            let line = host.line(for: control)
            if line.isWarning { PanelWarning(text: line.text, identifier: "camera.pro.line") }
            HStack(spacing: 4) {
                ForEach(ManualControl.allCases, id: \.self) { control in
                    ProTab(host: host, controller: controller, control: control)
                }
            }
            if control == .whiteBalance {
                KelvinValues(host: host, controller: controller)
                HStack(spacing: 10) {
                    slider(part)
                    tint
                }
            } else {
                HStack(spacing: 10) {
                    AutoPill(host: host, controller: controller, control: control).frame(width: 66)
                    slider(.kelvin)
                }
            }
        }
    }

    /// Its number stays also when the tab says it: without it the slider would
    /// grow under the finger.
    private func slider(_ part: ManualSlider.Part) -> some View {
        ManualSlider(host: host, controller: controller, control: control, part: part)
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
            .background(isOpen ? Palette.sheet : .clear, in: RoundedRectangle(cornerRadius: 10))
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

/// The usual lamps with one tap, each with the colour of its light.
struct KelvinValues: View {
    let host: CameraHost
    let controller: CameraController

    var body: some View {
        let used = controller.settingsInUse?.whiteBalance.value?.kelvin
        HStack(spacing: 5) {
            AutoPill(host: host, controller: controller, control: .whiteBalance)
            ForEach(host.quickKelvins, id: \.self) { kelvin in
                let isOn = used == kelvin
                Button {
                    host.use(kelvin: kelvin)
                } label: {
                    // On a small phone lying down the light is over its number.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 4) { lamp(kelvin, isOn: isOn) }
                        VStack(spacing: 2) { lamp(kelvin, isOn: isOn) }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(PanelPillStyle(isOn: isOn, padding: 4))
                .accessibilityLabel("\(String(Int(kelvin))) kelvin")
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }

    @ViewBuilder
    private func lamp(_ kelvin: Double, isOn: Bool) -> some View {
        Circle().fill(Color.light(kelvin: kelvin)).frame(width: 9, height: 9)
            .overlay(Circle().strokeBorder(isOn ? Palette.background.opacity(0.4) : .clear))
        Text(verbatim: "\(Int(kelvin))").monospacedDigit()
    }
}
