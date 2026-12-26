import CutmanAppModel
import SwiftUI

/// «Impostazioni»: upright the tiles, then a page with its way back; lying down
/// the list always there, with the page beside it.
struct SettingsSheet: View {
    @Bindable var host: CameraHost
    let model: AppModel
    let layout: CameraLayout
    let close: () -> Void
    @State private var isRestoring = false

    /// `nil` = the tiles.
    private var page: SettingsPage? { host.settingsPage ?? (layout.isLandscape ? .format : nil) }

    var body: some View {
        HStack(spacing: 0) {
            if layout.isLandscape {
                SettingsList(host: host, model: model)
                    // The corner, and the island, on the side of the edge.
                    .padding(.leading, layout.isMirrored ? 12 : 0)
            }
            SheetBody(
                title: page?.title ?? AppSheet.settings.title, identifier: AppSheet.settings.screenIdentifier,
                page: page.map { "settings.page.\($0.rawValue)" } ?? "settings.home", slide: host.settingsSlide,
                rows: AnyHashable(SettingsRows(host)), layout: layout, host: host, back: back,
                restore: restore, close: close
            ) {
                if let page {
                    SettingsPageContent(page: page, host: host, model: model)
                } else {
                    SettingsHome(host: host, model: model)
                }
            } footer: {
                if page == .format, let controller = host.controller, !controller.capabilities.lenses.isEmpty {
                    FormatBar(controller: controller)
                }
            }
            .undoBar(host, isShown: page != nil)
            .driveVideosBar(host, layout, isShown: page == .driveVideos)
        }
        .accessibilityHidden(isRestoring)
        .overlay {
            if isRestoring, let controller = host.controller {
                RestoreCard(host: host, controller: controller) { isRestoring = false }.transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: isRestoring)
        // Turned upright with the list open: there is no page under it.
        .onChange(of: page) { isRestoring = false }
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

    private var restore: (() -> Void)? {
        guard page?.hasRestore == true, host.controller != nil else { return nil }
        return { isRestoring = true }
    }

    private var back: (() -> Void)? {
        guard let page, page.parent != nil || !layout.isLandscape else { return nil }
        return { host.settingsPage = page.parent }
    }
}

/// What makes a row of a page come or go. Never a value under a finger: the
/// page would run after the slider.
private struct SettingsRows: Hashable {
    private let choices: [AnyHashable]

    @MainActor
    init(_ host: CameraHost) {
        guard let controller = host.controller else {
            choices = [host.failure != nil]
            return
        }
        let settings = controller.book.current
        choices = [
            settings.resolution, settings.wantedFPS, settings.shape, settings.stabilization, settings.antiflicker, settings.iso == .auto,
            settings.shutter == .auto, settings.lutID, settings.lutInVideo, settings.saveFormat, settings.custom.codec,
            settings.custom.proRes, settings.custom.colour, controller.lensID,
            controller.book.activeID, controller.book.isModified, controller.book.presets.count, controller.luts.count,
            controller.copiesToGallery, CameraWords.place(controller), host.waitingForCopy.count, host.isRecording,
            host.driveVideos?.shelf.videos?.map(\.id),
        ]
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
                case .driveVideos:
                    if let desk = host.driveVideos { DriveVideosPage(host: host, desk: desk) }
                case .buttons: ButtonsPage(host: host)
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
