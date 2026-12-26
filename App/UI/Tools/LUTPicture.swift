import CutmanCamera
import SwiftUI
import UniformTypeIdentifiers

/// The drawing of the app through a LUT: still, and the same everywhere.
struct LUTPicture: View {
    let controller: CameraController
    let id: String?
    var isDamaged = false

    var body: some View {
        Color.black
            .overlay {
                if isDamaged {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.red)
                } else if let image = controller.pictures.image(for: id) {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                }
            }
            .clipped()
            .accessibilityHidden(true)
            .task(id: isDamaged) { if !isDamaged { await controller.makePicture(of: id) } }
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
