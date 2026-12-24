import CutmanCamera
import SwiftUI
import UniformTypeIdentifiers

/// The LUTs over the picture (O2, O9): a live thumbnail each, the intensity,
/// «Confronta», «+».
struct LUTPanel: View {
    let host: CameraHost
    let controller: CameraController
    let isLandscape: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isLandscape {
                HStack(spacing: 12) {
                    intensity
                    compare
                    CloseButton(identifier: "camera.lut.close") { host.panel = nil }
                }
            } else {
                HStack(spacing: 10) {
                    Text("LUT · \(controller.lutName(controller.book.current.lutID))")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                    compare
                    CloseButton(identifier: "camera.lut.close") { host.panel = nil }
                }
                intensity
            }
            strip
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(Palette.background.opacity(0.88), in: Rectangle())
    }

    private var intensity: some View {
        let value = Double(controller.book.current.lutIntensity)
        let isOff = controller.book.current.lutID == nil || controller.isLUTMissing
        let text = "\(Int((value * 100).rounded())) %"
        return HStack(spacing: 12) {
            Text("Intensità").font(.footnote).foregroundStyle(Palette.text).accessibilityHidden(true)
            ValueSlider(name: "Intensità del LUT", value: value, text: isOff ? "Nessun LUT in uso" : text) { new in
                host.slide("intensity") { $0.lutIntensity = Float((new * 100).rounded() / 100) }
            }
            .accessibilityIdentifier("camera.lut.intensity")
            Text(isOff ? "–" : text)
                .font(.footnote.monospaced())
                .foregroundStyle(Palette.text)
                .frame(width: 48, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .disabled(isOff)
        .opacity(isOff ? 0.5 : 1)
    }

    private var compare: some View {
        Button("Confronta") { host.toggleCompare() }
            .buttonStyle(PanelPillStyle(isOn: host.isComparing, isDimmed: !controller.canCompareLUT))
            .fixedSize()
            .accessibilityValue(host.isComparing ? "Acceso" : "Spento")
            .accessibilityHint(controller.compareOffText ?? "A sinistra senza LUT, a destra con il LUT")
            .accessibilityIdentifier("camera.lut.compare")
    }

    private var strip: some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    tile(nil, name: LUTLibrary.noneName)
                    ForEach(controller.luts) { tile($0.id, name: $0.name, isDamaged: $0.isDamaged) }
                    AddLUTMenu(host: host) {
                        Image(systemName: "plus")
                            .font(.title3)
                            .foregroundStyle(Palette.text)
                            .frame(width: 48, height: 54)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(Palette.muted, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                            .contentShape(Rectangle())
                    }
                }
            }
            .onAppear { scroll.scrollTo(controller.book.current.lutID ?? "", anchor: .center) }
            .onChange(of: controller.book.current.lutID) { _, id in
                withAnimation { scroll.scrollTo(id ?? "", anchor: .center) }
            }
        }
        .frame(height: 54)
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
                .frame(width: 95, height: 54)
                .overlay(alignment: .bottom) {
                    Text(name)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                        .shadow(color: .black, radius: 2)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 3)
                        .frame(maxWidth: .infinity)
                        .background(
                            LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom))
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isOn ? Palette.yellow : .clear, lineWidth: 2))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(id ?? "")
        .accessibilityLabel(id == nil ? "Nessun LUT" : "LUT \(name)")
        .accessibilityHint(isDamaged ? "File rovinato" : "")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The live picture through a LUT; without one, a few sample colours.
struct LUTPicture: View {
    let host: CameraHost
    let controller: CameraController
    let id: String?
    var isDamaged = false

    var body: some View {
        Color.black
            .overlay {
                if isDamaged {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.red)
                } else if let image = controller.thumbnails.image(for: id) ?? host.samples.image(for: id) {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                }
            }
            .clipped()
            .accessibilityHidden(true)
            .task(id: id) { if !isDamaged { await host.sample(of: id) } }
    }
}

/// «+»: where a new LUT comes from. While it cannot be, it says why.
struct AddLUTMenu<Label: View>: View {
    let host: CameraHost
    @ViewBuilder let label: Label

    var body: some View {
        Group {
            if host.newLUTBlock == nil {
                Menu {
                    Button("Importa un file .cube", systemImage: "folder") { host.pickLUT() }
                    Button("Crea il tuo LUT", systemImage: "slider.horizontal.3") { host.createLUT() }
                } label: {
                    label
                }
            } else {
                Button { host.pickLUT() } label: { label.opacity(0.45) }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Aggiungi un LUT")
        .accessibilityHint(host.newLUTBlock ?? "")
        .accessibilityIdentifier("camera.lut.add")
    }
}

extension UTType {
    /// Every type iOS knows for a `.cube`: ours (Info.plist), and that of
    /// another app on the phone.
    static let cubeFiles: [UTType] = {
        let known = UTType.types(tag: "cube", tagClass: .filenameExtension, conformingTo: nil)
        return known.isEmpty ? [.data] : known
    }()
}
