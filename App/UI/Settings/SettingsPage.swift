import CutmanCamera
import SwiftUI

/// The pages of «Impostazioni» (Q10-Q19), in their order.
enum SettingsPage: String, CaseIterable, Identifiable {
    case format, stabilization, light, lut, preset, file, phone

    var id: String { rawValue }

    /// The six with a tile, that says the value in use.
    static let tiles: [SettingsPage] = [.format, .stabilization, .light, .lut, .preset, .file]

    /// The list of a phone lying down.
    static let list = tiles + [.phone]

    /// The page its way back leads to; `nil` = the tiles.
    var parent: SettingsPage? { nil }

    var title: String {
        switch self {
        case .format: String(localized: "Formato")
        case .stabilization: String(localized: "Stabilizzazione")
        case .light: String(localized: "Luce")
        case .lut: "LUT"
        case .preset: "Preset"
        case .file: String(localized: "File")
        case .phone: String(localized: "App e telefono")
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
        case .format:
            return "\(CameraWords.resolution(settings.resolution)) \(controller.usedFPS) · \(settings.fileFormat.name)"
        case .stabilization: return CameraWords.stabilization(StabilizationChoice(controller).used)
        case .light:
            let iso = settings.iso.value == nil
                ? String(localized: "ISO auto") : "ISO \(CameraSettings.text(iso: settings.iso))"
            return iso + (settings.antiflicker.text.map { " · \($0)" } ?? "")
        case .lut: return controller.lutName(settings.lutID)
        case .preset:
            return controller.book.active.map { $0.name + (controller.book.isModified
                    ? " · " + String(localized: "modificato") : "") } ?? String(localized: "Nessuno")
        case .file:
            if case .gallery = controller.storage.target { return String(localized: "In galleria") }
            // The gallery all the same, when the regia is not enough.
            return controller.storage.target == .noCopy && controller.copiesToGallery
                ? String(localized: "In galleria") : CameraWords.place(controller)
        case .phone: return ""
        }
    }
}
