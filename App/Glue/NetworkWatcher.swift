import Foundation
import Network

/// Calls `onChange` when the phone's network path changes (a Wi-Fi joined
/// or left, an interface up or down). It never reads which network it is
/// (that needs another entitlement): the model only learns that something
/// changed and asks the regia again.
final class NetworkWatcher {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.artiomivanov.cutmanai.network-watcher")

    init(onChange: @escaping @Sendable () -> Void) {
        monitor.pathUpdateHandler = { _ in onChange() }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
    }
}
