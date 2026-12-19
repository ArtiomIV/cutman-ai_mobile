import CutmanAppModel
import SwiftUI

@main
struct CutmanMobileApp: App {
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
        if let warning { model.toast.show(warning, .refused) }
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
