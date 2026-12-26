import CutmanCamera
import SwiftUI

/// The pages of «Impostazioni» (Q10-Q19), in their order.
enum SettingsPage: String, CaseIterable, Identifiable {
    case format, stabilization, light, lut, preset, file, buttons, phone
    /// Opened from «File».
    case saveFormat, savePlace, driveVideos

    var id: String { rawValue }

    /// The six with a tile, that says the value in use.
    static let tiles: [SettingsPage] = [.format, .stabilization, .light, .lut, .preset, .file]

    /// The list of a phone lying down.
    static let list = tiles + [.buttons, .phone]

    /// The page its way back leads to; `nil` = the tiles.
    var parent: SettingsPage? {
        [.saveFormat, .savePlace, .driveVideos].contains(self) ? .file : nil
    }

    /// «Ripristina» in its header. Not where nothing is of the camera, and not
    /// where the switches are of the app.
    var hasRestore: Bool { ![.phone, .driveVideos, .buttons].contains(self) }

    var title: String {
        switch self {
        case .format: String(localized: "Formato")
        case .stabilization: String(localized: "Stabilizzazione")
        case .light: String(localized: "Luce")
        case .lut: "LUT"
        case .preset: "Preset"
        case .file: String(localized: "File")
        case .buttons: String(localized: "Pulsanti")
        case .phone: String(localized: "App e telefono")
        case .saveFormat: String(localized: "Salva")
        case .savePlace: String(localized: "Dove salvare")
        case .driveVideos: String(localized: "Video sul supporto")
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
        case .file, .saveFormat, .savePlace, .driveVideos: PlainIcon(.file)
        case .buttons: PlainIcon(.buttons)
        case .phone: PlainIcon(.info)
        }
    }

    /// What is in use, under the title of the tile.
    @MainActor
    func value(_ host: CameraHost) -> String {
        // It does not wait for the camera.
        if self == .buttons { return CameraWords.buttons(host.buttons, on: host.parts.phoneButtons) }
        guard let controller = host.controller else { return "–" }
        let settings = controller.book.current
        switch self {
        case .format: return "\(CameraWords.resolution(settings.resolution)) · \(controller.usedFPS) fps"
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
            let place = CameraWords.place(controller)
            if settings.saveFormat.isLog { return "\(settings.saveFormat.name) · \(place)" }
            if case .drive = controller.storage.target { return place }
            return controller.copiesToGallery ? String(localized: "In galleria") : place
        case .saveFormat: return settings.saveFormat.name
        case .savePlace: return CameraWords.place(controller)
        case .driveVideos: return host.driveVideos?.shelf.videos.map { String($0.count) } ?? ""
        case .buttons, .phone: return ""
        }
    }
}

extension CameraWords {
    /// «Pulsanti», in the home of the settings.
    static func buttons(_ buttons: RecordButtons, on phone: PhoneButtons) -> String {
        guard phone.canListen else { return String(localized: "Serve iOS 17.2") }
        return switch (buttons.uses(.volumeUp), buttons.uses(.others)) {
        case (true, true): String(localized: "Registra")
        case (true, false): String(localized: "Solo volume su")
        case (false, true): String(localized: "Senza volume su")
        case (false, false): String(localized: "Spenti")
        }
    }
}
