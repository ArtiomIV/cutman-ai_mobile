import CutmanAppModel
import SwiftUI
import UIKit

/// The app shell: one tab per screen, the scanner and «modalità serata» over
/// everything, the message of the last action on top. No logic lives here:
/// every rule is in `AppModel` (package CutmanAppModel).
struct RootView: View {
    @Bindable var model: AppModel
    /// Fixtures freeze the screen (no loop, no camera check).
    var isLive = true
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView(selection: $model.selectedTab) {
            CameraScreen()
                .tabItem { Label(AppTab.camera.title, systemImage: AppTab.camera.systemImage) }
                .tag(AppTab.camera)
            VideoScreen(model: model)
                .tabItem { Label(AppTab.videos.title, systemImage: AppTab.videos.systemImage) }
                .tag(AppTab.videos)
            TransfersScreen(model: model)
                .tabItem { Label(AppTab.transfers.title, systemImage: AppTab.transfers.systemImage) }
                .tag(AppTab.transfers)
            ConnectionScreen(model: model)
                .tabItem { Label(AppTab.connection.title, systemImage: AppTab.connection.systemImage) }
                .tag(AppTab.connection)
            SettingsScreen(model: model)
                .tabItem { Label(AppTab.settings.title, systemImage: AppTab.settings.systemImage) }
                .tag(AppTab.settings)
        }
        .tint(Palette.yellow)
        .toasts(model.toast)
        .fullScreenCover(isPresented: $model.isScannerOpen) {
            ScannerScreen(model: model, checksCamera: isLive)
                .toasts(model.toast)
                .preferredColorScheme(.dark)
        }
        .fullScreenCover(isPresented: $model.isEveningMode) {
            EveningModeView(model: model)
                .toasts(model.toast)
                .preferredColorScheme(.dark)
        }
        .preferredColorScheme(.dark)
        .onChange(of: model.isEveningMode, initial: true) { _, on in
            // «Modalità serata»: the screen stays on while it is shown.
            UIApplication.shared.isIdleTimerDisabled = on
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            // `initial`: after a background launch (T16.13) the model waits
            // inactive, and the scene may appear already active.
            guard isLive else { return }
            model.setActive(phase == .active)
            if phase == .background {
                // The seconds iOS gives after leaving: what was recorded is
                // queued and its parts handed to the background session.
                BackgroundWork.wakeWithBackgroundTime(model)
            }
        }
        .task {
            // A recording cut by a crash is a normal video before the queue
            // looks for what to send.
            if isLive, let camera = CameraArchive.live {
                let recovered = await camera.store.recover()
                await model.start(loop: true)
                if let last = recovered.last {
                    model.toast.show("Registrazione recuperata dopo un'interruzione: \(last.originalName)", .done)
                }
                await camera.finishCopies()
                return
            }
            await model.start(loop: isLive)
        }
    }
}
