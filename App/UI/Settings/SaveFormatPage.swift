import CutmanCamera
import SwiftUI

/// «Salva»: the file the operator keeps (P1). Part of a preset.
struct SaveFormatPage: View {
    let host: CameraHost
    let controller: CameraController

    var body: some View {
        VStack(spacing: 8) {
            ForEach(SaveFormat.allCases, id: \.self) { row($0) }
        }
        Text(
            controller.conditions.regia == .notInUse
                ? String(localized: "Il Log non contiene il LUT: lo vedi solo sullo schermo.")
                : String(localized: "Il Log non contiene il LUT: lo vedi sullo schermo e nel video Standard."))
            .font(.footnote)
            .foregroundStyle(Palette.muted)
            .fixedSize(horizontal: false, vertical: true)
        if host.isRecording { SettingsNote(text: String(localized: "Bloccato mentre registri.")) }
    }

    private func row(_ format: SaveFormat) -> some View {
        let refusal = host.refusal(of: format)
        return ChoiceCard(
            title: format.name, detail: format.detail, warning: refusal,
            isOn: format == controller.book.current.saveFormat, isOff: refusal != nil || host.isRecording
        ) {
            Task { await host.change { $0.saveFormat = format } }
        } leading: {
            PlainIcon(.film).frame(width: 24, height: 24).foregroundStyle(Palette.text)
        }
        .accessibilityIdentifier("save.\(format.rawValue)")
    }
}
