import CutmanCamera
import SwiftUI

/// The pages of «Impostazioni» (Q10-Q19), in their order.
enum SettingsPage: String, CaseIterable, Identifiable {
    case format, stabilization, light, lut, preset, file, phone

    var id: String { rawValue }

    /// The six with a tile, that says the value in use.
    static let tiles: [SettingsPage] = [.format, .stabilization, .light, .lut, .preset, .file]

    var title: String {
        switch self {
        case .format: "Formato"
        case .stabilization: "Stabilizzazione"
        case .light: "Luce"
        case .lut: "LUT"
        case .preset: "Preset"
        case .file: "File"
        case .phone: "App e telefono"
        }
    }

    /// In the list of a phone lying down.
    var shortTitle: String { self == .phone ? "App" : title }

    @MainActor
    @ViewBuilder
    func icon(_ host: CameraHost) -> some View {
        let settings = host.controller?.book.current
        switch self {
        case .format: PlainIcon(.film)
        case .stabilization: StabilizationIcon(isOn: host.controller.map { StabilizationChoice($0).used != .off } ?? true)
        case .light: ISOIcon(position: host.position(.iso))
        case .lut: LUTIcon(colors: .of(lutID: settings?.lutID))
        case .preset: PresetIcon(selection: host.controller?.book.activeID)
        case .file: PlainIcon(.file)
        case .phone: PlainIcon(.info)
        }
    }

    /// What is in use, under the title of the tile.
    @MainActor
    func value(_ host: CameraHost) -> String {
        guard let controller = host.controller else { return "–" }
        let settings = controller.book.current
        switch self {
        case .format: return "\(CameraWords.resolution(settings.resolution)) · \(controller.usedFPS) fps"
        case .stabilization: return CameraWords.stabilization(StabilizationChoice(controller).used)
        case .light:
            let iso = settings.iso.value == nil ? "ISO auto" : "ISO \(CameraSettings.text(iso: settings.iso))"
            return iso + (settings.antiflicker ? " · 50 Hz" : "")
        case .lut: return controller.lutName(settings.lutID)
        case .preset:
            return controller.book.active.map { $0.name + (controller.book.isModified ? " · modificato" : "") } ?? "Nessuno"
        case .file: return controller.copiesToGallery ? "In galleria" : "Solo regia"
        case .phone: return ""
        }
    }
}
