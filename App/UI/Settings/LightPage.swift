import CutmanCamera
import SwiftUI

/// Q13: the ISO of the PRO panel, and the lights of the hall.
struct LightPage: View {
    let host: CameraHost
    let controller: CameraController

    var body: some View {
        Card {
            HStack(spacing: 12) {
                ISOIcon(position: host.position(.iso)).frame(width: 24, height: 24)
                Text("ISO \(controller.text(.iso))").condensed(.title2).monospacedDigit()
                Spacer(minLength: 8)
                AutoPill(host: host, controller: controller, control: .iso, fill: Palette.border).frame(width: 72)
            }
            .foregroundStyle(Palette.text)
            ManualSlider(host: host, controller: controller, control: .iso, showsValue: false)
            let line = host.line(for: .iso)
            if line.isWarning { SettingsNote(text: line.text) }
            Text("È lo stesso ISO del pannello PRO.").font(.footnote).foregroundStyle(Palette.muted)
        }
        SwitchCard(
            title: String(localized: "Antisfarfallio 50 Hz"), detail: String(localized: "Per le luci del palazzetto: solo 1/50 e 1/100"),
            isOn: Binding(
                get: { controller.book.current.antiflicker },
                set: { on in Task { await host.change { $0.antiflicker = on } } })
        ) { PlainIcon(.antiflicker) }
        .accessibilityIdentifier("settings.antiflicker")
        if case .tooFast? = host.limits?.antiflicker, let text = host.limits?.antiflicker.text { SettingsNote(text: text) }
    }
}
