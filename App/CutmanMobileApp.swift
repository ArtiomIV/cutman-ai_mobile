import CutmanAppModel
import CutmanTransfer
import SwiftUI

@main
struct CutmanMobileApp: App {
    /// The background session's wake-ups (T16.13).
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model: AppModel
    private let isLive: Bool
    /// Wi-Fi changes reach the model (PROTOCOL.md § 11.5, the hotspot screen).
    private let network: NetworkWatcher?

    init() {
        #if DEBUG
            // Screenshots and UI tests: `-cutmanFixture <name>` loads a state
            // in memory (Fixtures.swift, compiled only in Debug).
            if let fixture = Fixture.requested() {
                _model = State(initialValue: fixture.makeModel())
                isLive = false
                network = nil
                return
            }
        #endif
        let (dependencies, warning) = LiveComposition.dependencies()
        let model = AppModel(dependencies: dependencies)
        // Paired: the app opens on the camera (ARCHITETTURA § 8.1).
        if model.selectedTab == .videos { model.selectedTab = .camera }
        if let warning { model.toast.show(warning, .refused) }
        // Before the session exists: a part task iOS resumes at launch is
        // checked against the saved regia's pin.
        if let record = model.record {
            LiveBackgroundSession.shared.trust(hosts: record.hosts, port: record.port, pin: record.spkiPin)
        }
        AppLaunch.model = model
        _model = State(initialValue: model)
        isLive = true
        network = NetworkWatcher { Task { @MainActor in model.networkChanged() } }
    }

    var body: some Scene {
        WindowGroup {
            RootView(model: model, isLive: isLive)
        }
    }
}
