import CutmanCamera
import SwiftUI

/// Q13, S7: the ISO of the PRO panel, and the lights of the hall.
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
        antiflicker
    }

    private var antiflicker: some View {
        let chosen = controller.book.current.antiflicker
        return Card {
            HStack(spacing: 12) {
                PlainIcon(.antiflicker).frame(width: 24, height: 24)
                Text("Antisfarfallio").font(.callout.weight(.semibold))
            }
            .foregroundStyle(Palette.text)
            Segments(
                choices: Antiflicker.allCases.map { lights in
                    let name = lights.text ?? String(localized: "Spento")
                    return .init(value: lights, title: name, spoken: String(localized: "Antisfarfallio: \(name)"))
                },
                selected: chosen
            ) { lights in
                Task { await host.change { $0.antiflicker = lights } }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("settings.antiflicker")
            Text(Self.detail(chosen, now: host.limits?.antiflicker))
                .font(.footnote)
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            if let warning { SettingsNote(text: warning) }
        }
    }

    /// The other one, of the fixed ISO, is said under the ISO.
    private var warning: String? {
        switch host.limits?.antiflicker {
        case .tooFast?, .mayFlicker?: host.limits?.antiflicker.text
        default: nil
        }
    }

    /// Where these lights are, and what «Auto» uses at the rate of now.
    static func detail(_ lights: Antiflicker, now: AntiflickerState?) -> String {
        let place =
            switch lights {
            case .off: String(localized: "Le luci del palazzetto possono lampeggiare nel video.")
            case .hz50: String(localized: "Italia ed Europa.")
            case .hz60: String(localized: "Stati Uniti e altri Paesi a 60 Hz.")
            }
        guard case .automatic(let shutters)? = now, let longest = shutters.first, let shortest = shutters.last else { return place }
        let (long, short) = (CameraSettings.text(shutter: longest), CameraSettings.text(shutter: shortest))
        let used = long == short ? String(localized: "Su Auto usa \(long).") : String(localized: "Su Auto usa \(long) e \(short).")
        return "\(place) \(used)"
    }
}
