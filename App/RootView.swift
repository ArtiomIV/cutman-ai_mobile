import CutmanAppModel
import SwiftUI
import UIKit

/// The app shell: the camera is the only screen; the scanner and «modalità
/// serata» go over everything, the message of the last action on top. No logic
/// lives here: every rule is in `AppModel` (package CutmanAppModel).
struct RootView: View {
    @Bindable var model: AppModel
    let camera: CameraHost
    /// Fixtures freeze the screen (no loop, no camera check).
    var isLive = true
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        CameraScreen(host: camera, model: model)
            .tint(Palette.yellow)
            // Only the picture: not even the clock.
            .statusBarHidden(camera.isClean)
            .toasts(model.toast, isHidden: camera.isClean)
            .fullScreenCover(isPresented: $model.isScannerOpen) {
                ScannerScreen(model: model, checksCamera: isLive) { await camera.giveToScanner() }
                    .toasts(model.toast)
                    .onAppear { camera.scanner(isShown: true) }
                    .onDisappear { camera.scanner(isShown: false) }
            }
            .fullScreenCover(isPresented: $model.isEveningMode) {
                EveningModeView(model: model)
                    .toasts(model.toast)
            }
            .onChange(of: model.isEveningMode || camera.isRecording, initial: true) { _, on in
                // The only place that keeps the screen on: «modalità serata», or
                // the camera recording.
                UIApplication.shared.isIdleTimerDisabled = on
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                // `initial`: after a background launch (T16.13) the model waits
                // inactive, and the scene may appear already active.
                if isLive { model.setActive(phase == .active) }
                camera.scene(isActive: phase == .active, isBackground: phase == .background)
                guard isLive else { return }
                if phase == .background {
                    // The seconds iOS gives after leaving: what was recorded is
                    // queued and its parts handed to the background session; the
                    // recording that was running is closed first.
                    BackgroundWork.wakeWithBackgroundTime(model) { await camera.settled() }
                }
            }
            .task {
                // A recording cut by a crash is a normal video before the queue
                // looks for what to send.
                if isLive, let camera = CameraArchive.live {
                    let recovered = await camera.store.recover()
                    await model.start(loop: true)
                    if let last = recovered.last {
                        let isLeftOut = model.isLeftOut(recordingID: last.recordingID)
                        model.toast.show(
                            CameraWords.recovered(last.originalName, isLeftOut: isLeftOut, usesRegia: model.usesRegia), .done)
                    }
                    await self.camera.finishCopies()
                    return
                }
                await model.start(loop: isLive)
            }
    }
}
