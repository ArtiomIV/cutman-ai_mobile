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

    var message: String {
        switch self {
        case .eveningChanged: String(localized: "Invio automatico spento da solo: in regia è cambiata la serata.")
        case .timeUp: String(localized: "Invio automatico spento da solo: sono passate 18 ore da quando l'hai acceso.")
        case .oldVersion: String(localized: "Invio automatico spento da solo: ora vale solo per la serata in cui lo accendi.")
        }
    }

    var detail: String {
        switch self {
        case .eveningChanged: String(localized: "Si è spento da solo: in regia è cambiata la serata. Se ti serve, riaccendilo.")
        case .timeUp: String(localized: "Si è spento da solo: sono passate 18 ore da quando l'hai acceso. Se ti serve, riaccendilo.")
        case .oldVersion: String(localized: "Si è spento da solo: ora vale solo per la serata in cui lo accendi. Se ti serve, riaccendilo.")
        }
    }
}

/// What happened while nobody was looking. Kept as what it is, not as a
/// sentence: it is said in the language of the moment it is read.
enum Unsaid: Codable, Sendable, Hashable {
    case autoSendEnded(AutoSendEnd)
    /// How many videos the cleaning of an older version's queue took out.
    case oldQueueCleaned(Int)

    var text: String {
        switch self {
        case .autoSendEnded(let why): why.message
        case .oldQueueCleaned(let count):
            count == 1
                ? String(localized: "Ho tolto dalla coda 1 video della galleria messo in automatico. È ancora nel telefono.")
                : String(localized: "Ho tolto dalla coda \(String(count)) video della galleria messi in automatico. Sono ancora nel telefono.")
        }
    }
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
            ? String(localized: "Togliere dalla coda il video messo in automatico?")
            : String(localized: "Togliere dalla coda i \(String(ids.count)) video messi in automatico?")
    }
}
