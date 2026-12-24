import Foundation

/// «Invio automatico» as it is kept (ARCHITETTURA § 5.3): on for ONE evening,
/// from the instant it was turned on. Written whole at every change, so a
/// crash never leaves half of it.
public struct AutoSendState: Codable, Sendable, Hashable {
    /// On, or `nil`.
    public var session: AutoSendSession?
    /// Turned off, with one last look at the library still to do.
    public var closing: [AutoSendWindow] = []
    /// Why it went off by itself, until it is turned on again.
    public var ended: AutoSendEnd?

    public init(session: AutoSendSession? = nil, closing: [AutoSendWindow] = [], ended: AutoSendEnd? = nil) {
        self.session = session
        self.closing = closing
        self.ended = ended
    }
}

public struct AutoSendSession: Codable, Sendable, Hashable {
    /// Only videos created from here on are queued.
    public var since: Date
    /// The regia's evening it is for. `nil`: none was known yet, the first
    /// one the regia says is taken.
    public var eventID: String?

    /// It never lasts longer than this, whatever the regia says.
    public static let lifetime: TimeInterval = 18 * 3600

    public init(since: Date, eventID: String? = nil) {
        self.since = since
        self.eventID = eventID
    }
}

/// A session that was turned off: what was filmed in it, and nothing after,
/// may still be queued.
public struct AutoSendWindow: Codable, Sendable, Hashable {
    public var since: Date
    public var until: Date
    public var eventID: String?

    public init(since: Date, until: Date, eventID: String?) {
        self.since = since
        self.until = until
        self.eventID = eventID
    }
}

/// Why «Invio automatico» went off by itself.
public enum AutoSendEnd: String, Codable, Sendable, CaseIterable {
    case eveningChanged
    case timeUp
    /// Turned on by a version that kept no evening.
    case oldVersion

    var reason: String {
        switch self {
        case .eveningChanged: "in regia è cambiata la serata"
        case .timeUp: "sono passate 18 ore da quando l'hai acceso"
        case .oldVersion: "ora vale solo per la serata in cui lo accendi"
        }
    }

    var message: String { "Invio automatico spento da solo: \(reason)." }
    var detail: String { "Si è spento da solo: \(reason). Se ti serve, riaccendilo." }
}

/// The one-time cleaning of the queue an older version filled by itself.
struct OldQueueCleanup: Codable, Sendable, Hashable {
    /// How many videos it takes out (said at the end); written before the
    /// first one goes, so a cleaning cut short still tells the whole number.
    var found: Int
    var isDone: Bool
}

/// «Togli dalla coda»: asked before it is done.
public struct AutomaticRemovalQuestion: Sendable, Hashable {
    public let ids: [UUID]

    public var text: String {
        ids.count == 1
            ? "Togliere dalla coda il video messo in automatico?"
            : "Togliere dalla coda i \(ids.count) video messi in automatico?"
    }
}
