import CutmanCamera
import SwiftUI

/// Lens, resolution and rate together: what one allows depends on the others.
struct FormatPanel: View {
    let host: CameraHost
    let controller: CameraController
    let isLandscape: Bool

    var body: some View {
        ToolPanel {
            if let note { PanelWarning(text: note, identifier: "camera.format.note") }
            HStack(spacing: 6) { ForEach(controller.capabilities.lenses, content: lens) }
            FrameRateSegments(host: host, controller: controller)
            ResolutionSegments(host: host, controller: controller)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("camera.format.panel")
    }

    private var note: String? {
        if let lower = CameraWords.lowerRate(controller) { return lower }
        return (controller.active?.fps ?? 0) > 60 ? "A 120 le luci a 50 Hz possono sfarfallare." : nil
    }

    private func lens(_ lens: LensCapability) -> some View {
        let isOn = lens.id == controller.lensID
        let top = controller.capabilities.frameRates(lens: lens.id, resolution: controller.book.current.resolution).last
        return Button {
            Task { await host.select(lens: lens.id) }
        } label: {
            VStack(spacing: 0) {
                Text(CameraWords.lens(lens.zoom)).condensed(.body)
                Text(top.map { "max \($0)" } ?? "non c'è").font(.caption).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(isOn ? Palette.yellow : Palette.text)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(isOn ? Palette.sheet : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(top == nil)
        .opacity(top == nil ? 0.4 : 1)
        .accessibilityLabel("Obiettivo \(CameraWords.lens(lens.zoom)), \(top.map { "massimo \($0) fotogrammi" } ?? "non disponibile")")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
