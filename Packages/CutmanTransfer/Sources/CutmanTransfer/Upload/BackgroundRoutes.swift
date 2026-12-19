import CutmanProtocol
import Foundation

/// Which regia the app's background session works for, and where each
/// completion goes (T16.13). Pure: `LiveBackgroundSession` holds one under
/// its lock; `swift test` checks the rules.
///
/// - One regia at a time: trusting another pin forgets the earlier regia's
///   addresses and routes, so its tasks iOS restores are never accepted by
///   the new pin at the same address (they are cancelled, `isOurs`).
/// - A completion goes to the transport of its route; if that transport is
///   gone but the route is the same regia at another of its addresses (an
///   address failover), to that regia's latest transport; a route of no
///   trusted regia is dropped at once (never buffered for ever); a trusted
///   route with no transport yet (a background launch) waits for one.
struct BackgroundRoutes: Sendable {
    private(set) var pin: String?
    private var addresses: Set<String> = []
    private var routes: Set<String> = []

    enum Decision: Equatable {
        /// The index of the transport in the list given.
        case deliver(Int)
        case wait
        case drop
    }

    /// Trusts `pin` at these addresses (added to the same regia's).
    mutating func trust(hosts: [String], port: Int, pin: String) {
        if self.pin != pin {
            self.pin = pin
            addresses = []
            routes = []
        }
        for host in hosts {
            guard let endpoint = MobileEndpoint(host: host, port: port) else { continue }
            addresses.insert(Self.key(host: endpoint.host, port: endpoint.port))
            routes.insert(BackgroundTaskTag.route(endpoint: endpoint, pin: pin))
        }
    }

    /// The pin a TLS challenge at this address must match, if any.
    func pin(host: String, port: Int) -> String? {
        addresses.contains(Self.key(host: host, port: port)) ? pin : nil
    }

    /// A task of the trusted regia (any of its addresses).
    func isOurs(route: String) -> Bool {
        routes.contains(route)
    }

    /// Where a completion of `route` goes, among the live transports
    /// (latest last).
    func decide(route: String?, transports: [(route: String, pin: String)]) -> Decision {
        guard let route else { return .drop }
        if let exact = transports.lastIndex(where: { $0.route == route }) { return .deliver(exact) }
        guard isOurs(route: route), let pin else { return .drop }
        if let sibling = transports.lastIndex(where: { $0.pin == pin }) { return .deliver(sibling) }
        return .wait
    }

    static func key(host: String, port: Int) -> String {
        var bare = host.lowercased()
        if bare.hasPrefix("["), bare.hasSuffix("]") { bare = String(bare.dropFirst().dropLast()) }
        return "\(bare)|\(port)"
    }
}
