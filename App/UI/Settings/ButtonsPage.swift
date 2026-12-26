import SwiftUI

/// S8: the buttons of the phone that start and stop a recording.
struct ButtonsPage: View {
    let host: CameraHost

    private var phone: PhoneButtons { host.parts.phoneButtons }

    var body: some View {
        SwitchCard(
            title: String(localized: "Registra con i pulsanti"), detail: String(localized: "Un tocco parte, un altro ferma"), isOn: isOn
        ) {
            PlainIcon(.buttons)
        }
        .disabled(!phone.canListen)
        .opacity(phone.canListen ? 1 : 0.45)
        .accessibilityIdentifier("buttons.on")
        if phone.canListen {
            drawing
            row(.volumeUp, String(localized: "Volume su"), String(localized: "Spento: non fa niente"), .volumeUp)
            // One switch for two buttons: iOS does not say which one it was.
            if phone.hasCameraControl {
                row(
                    .others, String(localized: "Volume giù e Controllo fotocamera"),
                    String(localized: "iOS non li distingue. Spento: non fanno niente"), .volumeDown)
            } else {
                row(.others, String(localized: "Volume giù"), String(localized: "Spento: non fa niente"), .volumeDown)
            }
            note(Text("Funzionano solo con la camera davanti: con una finestra aperta non fanno partire niente."))
            note(Text("Con «Registra con i pulsanti» spento tornano a fare quello che fanno in iOS."))
        } else {
            SettingsNote(text: String(localized: "Per registrare con i pulsanti serve iOS 17.2 o successivo."))
        }
    }

    private var isOn: Binding<Bool> {
        Binding(get: { host.buttons.isOn && phone.canListen }, set: { host.buttons.turn($0) })
    }

    private func row(_ button: RecordButtons.Button, _ title: String, _ detail: String, _ icon: PlainIcon.Name) -> some View {
        SwitchCard(
            title: title, detail: detail,
            isOn: Binding(get: { host.buttons.uses(button) }, set: { host.buttons.use(button, $0) })
        ) {
            PlainIcon(icon)
        }
        .disabled(!host.buttons.isOn)
        .opacity(host.buttons.isOn ? 1 : 0.45)
        .accessibilityIdentifier("buttons.\(button)")
    }

    private var drawing: some View {
        HStack(spacing: 16) {
            ButtonsDrawing(
                isUpOn: host.buttons.uses(.volumeUp), isDownOn: host.buttons.uses(.others), hasCameraControl: phone.hasCameraControl
            )
            .frame(width: 96, height: 120)
            VStack(alignment: .leading, spacing: 8) {
                Text("A sinistra il **volume**, su e giù.")
                if phone.hasCameraControl { Text("A destra il **Controllo fotocamera**.") }
            }
            .font(.subheadline)
            .foregroundStyle(Palette.text)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 14))
    }

    private func note(_ text: Text) -> some View {
        text
            .font(.footnote)
            .foregroundStyle(Palette.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The phone from the front: yellow, the buttons that record.
struct ButtonsDrawing: View {
    let isUpOn: Bool
    let isDownOn: Bool
    let hasCameraControl: Bool

    private static let grid = IconGrid(size: CGSize(width: 120, height: 150))

    var body: some View {
        ZStack {
            IconArea(path: .box(26, 6, 68, 138, corner: 13), ink: Palette.background, grid: Self.grid)
            line(.box(26, 6, 68, 138, corner: 13), 2.5, Palette.strongBorder)
            IconArea(path: .box(49, 13, 22, 6, corner: 3), ink: Palette.border, grid: Self.grid)
            line(.circle(60, 126, radius: 8), 2, Palette.text)
            IconArea(path: .circle(60, 126, radius: 5), ink: Palette.red, grid: Self.grid)
            button(Path(svg: "M21 44v15"), isUpOn)
            button(Path(svg: "M21 65v15"), isDownOn)
            if hasCameraControl { button(Path(svg: "M99 84v22"), isDownOn) }
        }
        .animation(.easeOut(duration: 0.18), value: [isUpOn, isDownOn])
        .accessibilityHidden(true)
    }

    private func button(_ path: Path, _ isOn: Bool) -> some View {
        line(path, 6, isOn ? Palette.yellow : Palette.strongBorder)
    }

    private func line(_ path: Path, _ width: CGFloat, _ ink: Color) -> some View {
        IconLine(path: path, width: width, ink: ink, grid: Self.grid)
    }
}
