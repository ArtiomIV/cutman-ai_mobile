import CutmanAppModel
import SwiftUI

/// «Impostazioni»: upright the tiles, then a page with its way back; lying down
/// the list always there, with the page beside it.
struct SettingsSheet: View {
    @Bindable var host: CameraHost
    let model: AppModel
    let layout: CameraLayout
    let close: () -> Void

    var body: some View {
        Group {
            if layout.isLandscape {
                HStack(spacing: 0) {
                    SettingsList(host: host, model: model)
                        // The corner, and the island, on the side of the edge.
                        .padding(.leading, layout.isMirrored ? 12 : 0)
                    let page = host.settingsPage ?? .format
                    sheet(page, back: page.parent.map { parent in { host.settingsPage = parent } })
                }
            } else if let page = host.settingsPage {
                sheet(page) { host.settingsPage = page.parent }
            } else {
                SheetBody(
                    title: AppSheet.settings.title, identifier: AppSheet.settings.screenIdentifier, page: "settings.home",
                    layout: layout, host: host, close: close
                ) { SettingsHome(host: host, model: model) }
            }
        }
        .onAppear { host.watchValues(true, for: "settings") }
        .onDisappear {
            host.watchValues(false, for: "settings")
            host.settingsPage = nil
        }
        .task {
            await host.prepare()
            // It may be made only now.
            host.controller?.watchValues(!host.valueViewers.isEmpty)
        }
    }

    private func sheet(_ page: SettingsPage, back: (() -> Void)?) -> some View {
        SheetBody(
            title: page.title, identifier: AppSheet.settings.screenIdentifier, page: "settings.page.\(page.rawValue)",
            layout: layout, host: host, back: back, close: close
        ) { SettingsPageContent(page: page, host: host, model: model) }
        .id(page)
        .undoBar(host)
    }
}

private struct SettingsPageContent: View {
    let page: SettingsPage
    let host: CameraHost
    let model: AppModel

    var body: some View {
        if page == .phone {
            PhonePage(model: model, host: host)
        } else if let controller = host.controller {
            if controller.capabilities.lenses.isEmpty, [.format, .stabilization, .light].contains(page) {
                SettingsNote(text: String(localized: "La fotocamera non è disponibile su questo dispositivo."))
            } else {
                switch page {
                case .format: FormatPage(host: host, controller: controller)
                case .stabilization: StabilizationPage(host: host, controller: controller)
                case .light: LightPage(host: host, controller: controller)
                case .lut: LUTPage(host: host, controller: controller)
                case .preset: PresetPage(host: host, controller: controller)
                case .file: FilePage(host: host, controller: controller)
                case .saveFormat: SaveFormatPage(host: host, controller: controller)
                case .savePlace: SavePlacePage(host: host, controller: controller)
                case .phone: EmptyView()
                }
            }
        } else if host.failure != nil {
            SettingsNote(text: String(localized: "La fotocamera non si è accesa: chiudi le impostazioni e riprova."))
        } else {
            ProgressView().tint(Palette.yellow).frame(maxWidth: .infinity).padding(40)
        }
    }
}
