import CutmanAppModel
import CutmanCamera
import SwiftUI

/// The LUTs over the picture (Q21, Q6): the one in use, how much of it, the
/// comparison, and a live thumbnail each.
struct LUTPanel: View {
    let host: CameraHost
    let controller: CameraController

    private var isOff: Bool { controller.book.current.lutID == nil || controller.isLUTMissing }

    var body: some View {
        ToolPanel {
            HStack(spacing: 10) {
                Text(controller.lutName(controller.book.current.lutID))
                    .condensed(.title3)
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(width: 90, alignment: .leading)
                    .accessibilityHidden(true)
                intensity
                compare
            }
            LUTStrip(host: host, controller: controller)
        }
    }

    private var intensity: some View {
        let value = Double(controller.book.current.lutIntensity)
        let percent = Int((value * 100).rounded())
        return HStack(spacing: 10) {
            ValueSlider(name: String(localized: "Intensità del LUT"), value: value, text: isOff
                    ? String(localized: "Nessun LUT in uso") : ScreenFormat.percent(whole: percent)) { new in
                host.slide("intensity") { $0.lutIntensity = Float((new * 100).rounded() / 100) }
            }
            .accessibilityIdentifier("camera.lut.intensity")
            Text(isOff ? "–" : "\(percent)")
                .condensed(.body)
                .monospacedDigit()
                .foregroundStyle(Palette.text)
                .frame(width: 32, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .disabled(isOff)
        .opacity(isOff ? 0.5 : 1)
    }

    private var compare: some View {
        Button {
            host.toggleCompare()
        } label: {
            PlainIcon(.compare)
                .frame(width: 24, height: 24)
                .foregroundStyle(host.isComparing ? Palette.yellow : Palette.text)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(controller.canCompareLUT ? 1 : 0.45)
        .accessibilityLabel("Confronta")
        .accessibilityValue(host.isComparing ? String(localized: "Acceso") : String(localized: "Spento"))
        .accessibilityHint(controller.compareOffText ?? String(localized: "A sinistra senza LUT, a destra con il LUT"))
        .accessibilityIdentifier("camera.lut.compare")
    }
}

/// The thumbnails, side by side, with «+» at the end.
private struct LUTStrip: View {
    let host: CameraHost
    let controller: CameraController

    var body: some View {
        HStack(spacing: 8) {
            ScrollViewReader { scroll in
                TileRow(corner: 8) {
                    tile(nil, name: LUTLibrary.noneName)
                    ForEach(controller.luts) { tile($0.id, name: $0.name, isDamaged: $0.isDamaged) }
                }
                .onAppear { scroll.scrollTo(controller.book.current.lutID ?? "", anchor: .center) }
                .onChange(of: controller.book.current.lutID) { _, id in
                    withAnimation { scroll.scrollTo(id ?? "", anchor: .center) }
                }
            }
            AddLUTMenu(host: host) { PlusTile() }
        }
        .frame(height: 44)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .topLeading) {
            if let reason = controller.thumbnailsOffText {
                Text("Anteprime ferme")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Palette.text)
                    .padding(4)
                    .background(Color.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 4))
                    .accessibilityLabel(reason)
                    .allowsHitTesting(false)
            }
        }
        .onAppear { host.showThumbnails(true, for: "strip") }
        .onDisappear { host.showThumbnails(false, for: "strip") }
    }

    private func tile(_ id: String?, name: String, isDamaged: Bool = false) -> some View {
        let isOn = controller.book.current.lutID == id
        return Button {
            Task { await host.choose(lut: id) }
        } label: {
            LUTPicture(host: host, controller: controller, id: id, isDamaged: isDamaged)
                .frame(width: 52, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isOn ? Palette.yellow : .clear, lineWidth: 2))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(id ?? "")
        .accessibilityLabel(id == nil ? String(localized: "Nessun LUT") : "LUT \(name)")
        .accessibilityHint(isDamaged ? String(localized: "File rovinato") : "")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
