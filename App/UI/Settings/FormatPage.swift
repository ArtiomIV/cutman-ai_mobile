import CutmanCamera
import SwiftUI

/// Q11: resolution, rate, and how long it still fits.
struct FormatPage: View {
    let host: CameraHost
    let controller: CameraController

    var body: some View {
        Card {
            title(String(localized: "Risoluzione"))
            ResolutionSegments(host: host, controller: controller)
            title(String(localized: "Fotogrammi al secondo"))
            FrameRateSegments(host: host, controller: controller)
            if let why = CameraWords.missingRates(controller) { SettingsNote(text: why) }
            if host.isRecording { SettingsNote(text: String(localized: "Bloccato mentre registri.")) }
        }
        .disabled(host.isRecording)
        if let left = controller.minutesLeft {
            Card {
                HStack(spacing: 14) {
                    PlainIcon(.film).frame(width: 30, height: 30).foregroundStyle(Palette.text)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(CameraWords.minutes(left)).condensed(.title).monospacedDigit().foregroundStyle(Palette.text)
                        Text("ancora da registrare con \(CameraWords.resolution(controller.book.current.resolution)) \(String(controller.usedFPS))")
                            .font(.footnote)
                            .foregroundStyle(Palette.muted)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("settings.minutes")
            }
        }
        if controller.usedFPS > 60 {
            SettingsNote(text: String(localized: "A \(String(controller.usedFPS)) la stabilizzazione si spegne da sola."))
        }
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
    }
}

extension CameraController {
    /// Of this lens, with the wanted resolution and rate.
    var usedFPS: Int {
        let wanted = book.current
        return capabilities.resolve(wanted: wanted.wantedFPS, lens: lensID, resolution: wanted.resolution)?.fps
            ?? wanted.wantedFPS
    }
}
