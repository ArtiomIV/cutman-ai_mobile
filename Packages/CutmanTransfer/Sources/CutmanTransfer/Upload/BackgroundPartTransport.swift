import CryptoKit
import CutmanProtocol
import Foundation

// The background transport (T16.13, ARCHITETTURA § 5.1-5.2): parts go through
// iOS's background `URLSession`, which keeps sending while the app is
// suspended or killed by the system (proven on a real iPhone in M0, T16.2).
// The session itself lives in the app (`App/Glue/BackgroundSession.swift`):
// a background session cannot run in `swift test`. Everything that decides
// is here, as pure types, tested with a fake session.

/// The `taskDescription` of a part task: which part, of which opening, to
/// which regia. iOS keeps it across relaunches; it is how a completion that
/// arrives in a new process is recognised.
///
///     cm1|<item UUID>|<epoch>|<upload id>|<index>|<route>
///
/// `route` is a digest of the regia's address and pin: a task aimed at
/// another regia (an earlier pairing) is neither counted nor reported.
public struct BackgroundTaskTag: Sendable, Hashable {
    public let itemID: UUID
    public let epoch: Int
    public let uploadID: String
    public let index: Int
    public let route: String

    static let prefix = "cm1"

    public init(itemID: UUID, epoch: Int, uploadID: String, index: Int, route: String) {
        self.itemID = itemID
        self.epoch = epoch
        self.uploadID = uploadID
        self.index = index
        self.route = route
    }

    public init(part: PartUpload, route: String) {
        self.init(itemID: part.itemID, epoch: part.epoch, uploadID: part.uploadID, index: part.index, route: route)
    }

    public var text: String {
        [Self.prefix, itemID.uuidString, String(epoch), uploadID, String(index), route].joined(separator: "|")
    }

    /// Strict: anything else (another app version's tasks, a damaged
    /// description) is not ours.
    public init?(_ text: String?) {
        guard let text, text.utf8.count <= 256 else { return nil }
        let pieces = text.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard pieces.count == 6, pieces[0] == Self.prefix, let itemID = UUID(uuidString: pieces[1]),
            let epoch = Int(pieces[2]), epoch >= 0, Base64URLCheck.isID(pieces[3]), let index = Int(pieces[4]),
            index >= 0, pieces[5].utf8.count == 16, pieces[5].utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) })
        else { return nil }
        self.init(itemID: itemID, epoch: epoch, uploadID: pieces[3], index: index, route: pieces[5])
    }

    /// 16 hex digits of SHA-256 over the address and the pin.
    public static func route(endpoint: MobileEndpoint, pin: String) -> String {
        let digest = SHA256.hash(data: Data("\(endpoint.host)|\(endpoint.port)|\(pin)".utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

/// A task of the background session, as `getAllTasks` lists it.
public struct BackgroundTaskInfo: Sendable, Hashable {
    public let taskID: Int
    public let tag: String?

    public init(taskID: Int, tag: String?) {
        self.taskID = taskID
        self.tag = tag
    }
}

/// How a background task ended (from `didCompleteWithError`).
public struct BackgroundCompletion: Sendable, Equatable {
    public let taskID: Int
    public let tag: String?
    public let httpStatus: Int?
    public let body: Data
    /// nil: no transport error.
    public let error: URLError.Code?
    /// The pin check refused the server during this task.
    public let pinRejected: Bool

    public init(taskID: Int, tag: String?, httpStatus: Int?, body: Data, error: URLError.Code?, pinRejected: Bool) {
        self.taskID = taskID
        self.tag = tag
        self.httpStatus = httpStatus
        self.body = body
        self.error = error
        self.pinRejected = pinRejected
    }

    /// The part's result. Any transport error is a network error, even
    /// `-997` (the background daemon lost) with a 200: the part may well be
    /// in, so the queue asks `GET /uploads/{id}` before sending it again
    /// (PROTOCOL.md § 1; in M0, 5 parts logged -997 had arrived). `-999`
    /// after a force-quit is the same: the queue asks, then resends only
    /// what is missing.
    public var result: Result<PartReceived, PartFailure> {
        if pinRejected { return .failure(.serverIdentityMismatch) }
        if let error { return .failure(.transport(error)) }
        guard let httpStatus else { return .failure(.invalidResponse) }
        guard (200..<300).contains(httpStatus) else {
            return .failure(.api(APIError.from(httpStatus: httpStatus, body: body)))
        }
        guard let received = try? ProtocolJSON.makeDecoder().decode(PartReceived.self, from: body) else {
            return .failure(.invalidResponse)
        }
        return .success(received)
    }
}

/// The background session as the transport needs it. Live: the app's one
/// `URLSession.background` (never invalidated: one per process, re-created
/// with the same identifier at every launch); tests: a fake.
public protocol BackgroundUploadSession: Sendable {
    /// Every task the session still has (alive across relaunches).
    func tasks() async -> [BackgroundTaskInfo]
    /// Starts an upload task of `fileURL` with `tag` as its description.
    /// nil: the session refused (no task).
    func upload(_ request: URLRequest, fromFile fileURL: URL, tag: String) async -> Int?
    func cancel(_ taskIDs: [Int]) async
}

/// The completion handlers of `handleEventsForBackgroundURLSession`. A LIST
/// (in M0 iOS called it several times before one `urlSessionDidFinishEvents`)
/// fired once iOS has delivered every event AND the queue has handled each
/// one (iOS may suspend the app as soon as they are called).
public final class BackgroundEventsTracker: @unchecked Sendable {
    // @unchecked: every field is touched only under `lock`.
    private let lock = NSLock()
    private var handlers: [(ticket: Int, call: @Sendable () -> Void)] = []
    private var nextTicket = 0
    private var handling = 0
    private var finished = false

    public init() {}

    /// A handler of `handleEventsForBackgroundURLSession`. If iOS already
    /// said it delivered everything and nothing is being handled, it fires
    /// at once (the worst case is a short suspension: the session then
    /// delivers at the next wake, nothing is lost).
    /// - Returns: its ticket, for `fire(through:)`.
    @discardableResult
    public func add(_ handler: @escaping @Sendable () -> Void) -> Int {
        let (ticket, now) = lock.withLock { () -> (Int, Bool) in
            nextTicket += 1
            if finished, handling == 0 {
                finished = false
                return (nextTicket, true)
            }
            handlers.append((nextTicket, handler))
            return (nextTicket, false)
        }
        if now { handler() }
        return ticket
    }

    /// An event is being handed to the queue.
    public func began() {
        lock.withLock { handling += 1 }
    }

    /// That event was handled.
    public func ended() {
        let ready = lock.withLock { () -> [@Sendable () -> Void] in
            handling = max(0, handling - 1)
            return takeIfDone()
        }
        ready.forEach { $0() }
    }

    /// `urlSessionDidFinishEvents`: iOS delivered everything.
    public func eventsFinished() {
        let ready = lock.withLock { () -> [@Sendable () -> Void] in
            finished = true
            return takeIfDone()
        }
        ready.forEach { $0() }
    }

    /// The bound of one wake-up: its handler (and any older one) is never
    /// kept past it (an event the queue never finishes would keep iOS
    /// waiting, and iOS then kills the app). A later wake-up's handler
    /// keeps its own bound.
    public func fire(through ticket: Int) {
        let ready = lock.withLock { () -> [@Sendable () -> Void] in
            let due = handlers.filter { $0.ticket <= ticket }
            guard !due.isEmpty else { return [] }
            handlers.removeAll { $0.ticket <= ticket }
            if handlers.isEmpty { finished = false }
            return due.map(\.call)
        }
        ready.forEach { $0() }
    }

    /// Every handler, now.
    public func fireNow() {
        fire(through: Int.max)
    }

    public var waitingHandlers: Int { lock.withLock { handlers.count } }

    private func takeIfDone() -> [@Sendable () -> Void] {
        guard finished, handling == 0, !handlers.isEmpty else { return [] }
        finished = false
        defer { handlers = [] }
        return handlers.map(\.call)
    }
}

/// `PartTransport` over the background session, for one regia (address and
/// pin). Several may exist in a process (a new pairing makes a new one);
/// the session is shared, and each sees only its own route's tasks.
public actor BackgroundPartTransport: PartTransport {
    private struct Key: Hashable {
        let uploadID: String
        let index: Int
    }

    private struct Live {
        /// nil while `upload` is being asked for it.
        var taskID: Int?
        let epoch: Int
    }

    public nonisolated let route: String
    private let baseURL: URL
    private let session: any BackgroundUploadSession
    private weak var sink: (any PartEventSink)?
    private var live: [Key: Live] = [:]
    /// Tasks this transport cancelled, and when: their end is not an event.
    /// Kept `cancelledMemory` at most (an end that never comes, because the
    /// session dropped it, must not keep its entry for ever; one later than
    /// that is an old opening's, which the queue ignores by its epoch).
    private var cancelledByUs: [Int: Date] = [:]
    static let cancelledMemory: TimeInterval = 600
    private let now: @Sendable () -> Date
    private var invalidated = false
    /// The first `getAllTasks`: nothing is decided before it (a relaunch
    /// would queue again what iOS still holds).
    private var loading: Task<Void, Never>?
    private var loaded = false
    /// Events that came before `attach` (a background launch).
    private var early: [PartEvent] = []
    static let earlyLimit = 1000

    public init(endpoint: MobileEndpoint, pin: String, session: any BackgroundUploadSession) {
        route = BackgroundTaskTag.route(endpoint: endpoint, pin: pin)
        baseURL = endpoint.baseURL
        self.session = session
        now = Date.init
    }

    /// For the tests: any base URL, any clock.
    init(
        baseURL: URL, route: String, session: any BackgroundUploadSession,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.route = route
        self.baseURL = baseURL
        self.session = session
        self.now = now
    }

    /// Tasks cancelled and not ended yet (tests).
    var cancelledCount: Int { cancelledByUs.count }

    private func rememberCancelled(_ ids: some Sequence<Int>) {
        let at = now()
        cancelledByUs = cancelledByUs.filter { at.timeIntervalSince($0.value) < Self.cancelledMemory }
        for id in ids { cancelledByUs[id] = at }
    }

    public func attach(_ sink: any PartEventSink) {
        self.sink = sink
        let pending = early
        early = []
        guard !pending.isEmpty else { return }
        // Never inside `attach` (the queue may hold a lane): from a task.
        Task { [weak sink] in
            for event in pending { await sink?.handle(event) }
        }
    }

    /// Reads what the session holds (once) and keeps this route's tasks.
    /// Tasks of another route (an earlier regia) are cancelled: they would
    /// only fail its pin.
    private func ensureLoaded() async {
        if loaded { return }
        if loading == nil {
            loading = Task { [session] in
                let tasks = await session.tasks()
                await self.reconcile(tasks)
            }
        }
        await loading?.value
    }

    private func reconcile(_ tasks: [BackgroundTaskInfo]) async {
        guard !loaded else { return }
        var foreign: [Int] = []
        for task in tasks {
            guard let tag = BackgroundTaskTag(task.tag) else { continue }
            guard tag.route == route else {
                foreign.append(task.taskID)
                continue
            }
            let key = Key(uploadID: tag.uploadID, index: tag.index)
            if let current = live[key], current.epoch >= tag.epoch { continue }
            live[key] = Live(taskID: task.taskID, epoch: tag.epoch)
        }
        loaded = true
        if !foreign.isEmpty {
            rememberCancelled(foreign)
            await session.cancel(foreign)
        }
    }

    public func start(_ parts: [PartUpload], token: Secret) async {
        await ensureLoaded()
        for part in parts {
            guard !invalidated else { return }
            let key = Key(uploadID: part.uploadID, index: part.index)
            if let current = live[key] {
                // The same opening's part is on its way; an earlier
                // opening's is replaced (its end sends no event).
                guard current.epoch < part.epoch else { continue }
                if let old = current.taskID {
                    rememberCancelled([old])
                    await session.cancel([old])
                }
            }
            let size = (try? FileManager.default.attributesOfItem(atPath: part.fileURL.path)[.size] as? Int64) ?? nil
            guard let request = PartRequest.make(baseURL: baseURL, part: part, token: token), size == part.length
            else {
                // Same rule as the foreground: a part that is not what it
                // claims is never sent.
                live[key] = nil
                deliver(PartEvent(part: part, result: .failure(.fileUnreadable)))
                continue
            }
            live[key] = Live(taskID: nil, epoch: part.epoch)
            let tag = BackgroundTaskTag(part: part, route: route).text
            let taskID = await session.upload(request, fromFile: part.fileURL, tag: tag)
            guard live[key]?.epoch == part.epoch, live[key]?.taskID == nil else {
                // Cancelled or replaced while the task was being made.
                if let taskID {
                    rememberCancelled([taskID])
                    await session.cancel([taskID])
                }
                continue
            }
            if let taskID {
                live[key] = Live(taskID: taskID, epoch: part.epoch)
            } else {
                live[key] = nil
                deliver(PartEvent(part: part, result: .failure(.transport(.cannotCreateFile))))
            }
        }
    }

    public func inFlight(uploadID: String) async -> Set<Int> {
        await ensureLoaded()
        return Set(live.keys.filter { $0.uploadID == uploadID }.map(\.index))
    }

    public func cancel(uploadID: String) async {
        await ensureLoaded()
        var ids: [Int] = []
        for (key, current) in live where key.uploadID == uploadID {
            live[key] = nil
            if let taskID = current.taskID { ids.append(taskID) }
        }
        guard !ids.isEmpty else { return }
        rememberCancelled(ids)
        await session.cancel(ids)
    }

    public func invalidate() async {
        guard !invalidated else { return }
        invalidated = true
        sink = nil
        early = []
        await ensureLoaded()
        let ids = live.values.compactMap(\.taskID)
        live = [:]
        rememberCancelled(ids)
        if !ids.isEmpty { await session.cancel(ids) }
    }

    public var isInvalidated: Bool { invalidated }

    /// A task of the session ended (the app's session delegate calls it,
    /// for every task: the others' are ignored here). `sameRegia`: the
    /// session checked that the task's route is this regia's, maybe at
    /// another of its addresses (an address failover).
    public func completed(_ completion: BackgroundCompletion, sameRegia: Bool = false) async {
        guard let tag = BackgroundTaskTag(completion.tag), tag.route == route || sameRegia else { return }
        // After the first listing: a task listed as running and then ended
        // must not stay in `live` (the queue would wait for it forever).
        await ensureLoaded()
        if cancelledByUs.removeValue(forKey: completion.taskID) != nil { return }
        guard !invalidated else { return }
        let key = Key(uploadID: tag.uploadID, index: tag.index)
        if let current = live[key] {
            // A newer opening's task replaced this one: its end says nothing.
            if current.epoch > tag.epoch { return }
            if current.taskID == completion.taskID || current.taskID == nil { live[key] = nil }
        }
        let event = PartEvent(
            itemID: tag.itemID, epoch: tag.epoch, uploadID: tag.uploadID, index: tag.index, result: completion.result)
        if let sink {
            await sink.handle(event)
        } else {
            deliver(event)
        }
    }

    /// An event for later (no sink yet), or now from a task.
    private func deliver(_ event: PartEvent) {
        if let sink {
            Task { await sink.handle(event) }
        } else if early.count < Self.earlyLimit {
            early.append(event)
        }
    }
}

/// The request of one part: `PUT /uploads/{id}/parts/{n}` with the upload
/// token, the part's SHA-256 and length (both transports).
enum PartRequest {
    static func make(baseURL: URL, part: PartUpload, token: Secret) -> URLRequest? {
        guard Base64URLCheck.isID(part.uploadID), part.index >= 0,
            let url = URL(string: baseURL.absoluteString + "/uploads/\(part.uploadID)/parts/\(part.index)")
        else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.httpShouldHandleCookies = false
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(part.sha256, forHTTPHeaderField: "X-Part-SHA256")
        request.setValue(String(part.length), forHTTPHeaderField: "Content-Length")
        request.setValue("Bearer \(token.revealed)", forHTTPHeaderField: "Authorization")
        return request
    }
}
