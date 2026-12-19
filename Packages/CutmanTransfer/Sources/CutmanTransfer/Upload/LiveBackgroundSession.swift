import CutmanProtocol
import Foundation

/// The app's one background `URLSession` (T16.13, ARCHITETTURA § 5.1): iOS
/// keeps sending its parts while the app is suspended, and wakes the app
/// (`handleEventsForBackgroundURLSession`) when they end, even after the
/// system killed it. Never invalidated: one per process, re-created with the
/// same identifier at every launch, which reattaches the tasks iOS kept.
///
/// - The pin: a background session's TLS challenge is session-level (proven
///   in M0): the pin is looked up by the challenge's host and port, from
///   the regias trusted with `trust` / `transport`. An address with no pin
///   is refused, never trusted by the system's rules.
/// - The completions go, in order, to the transport of their route; those
///   that come before any transport (a background launch, before the model
///   opened its session) wait for one.
/// - `tracker` holds the app delegate's completion handlers until every
///   event is handled.
///
/// Lives in this package (not the app) so the app's tests can drive it
/// against the real regia on the simulator; `swift test` never makes one.
public final class LiveBackgroundSession: NSObject, BackgroundUploadSession, URLSessionDataDelegate,
    @unchecked Sendable
{
    // @unchecked: every mutable field is touched only under `lock`; the
    // session's delegate queue is serial.
    public static let identifier = "com.artiomivanov.cutmanai.parts"
    public static let shared = LiveBackgroundSession(identifier: identifier)

    /// A part's answer is small (`PartReceived` or an error): more is not kept.
    static let bodyLimit = 64 * 1024
    /// A pin refused this recently on a task's address explains its `-999`.
    static let rejectionWindow: TimeInterval = 60
    static let bufferLimit = 1000

    public let tracker = BackgroundEventsTracker()
    private let identifier: String
    private let lock = NSLock()
    private var session: URLSession?
    private var pins: [String: String] = [:]
    private var rejectedAt: [String: Date] = [:]
    private var bodies: [Int: Data] = [:]
    private var transports: [WeakTransport] = []
    private var waiting: [BackgroundCompletion] = []
    private let events: AsyncStream<BackgroundCompletion>.Continuation

    private final class WeakTransport: @unchecked Sendable {
        // @unchecked: written once, read under the owner's lock.
        weak var value: BackgroundPartTransport?
        let route: String

        init(_ value: BackgroundPartTransport) {
            self.value = value
            route = value.route
        }
    }

    init(identifier: String) {
        self.identifier = identifier
        let (stream, continuation) = AsyncStream.makeStream(of: BackgroundCompletion.self)
        events = continuation
        super.init()
        // One consumer: the completions reach the queue in the order iOS
        // gave them.
        Task { [weak self] in
            for await completion in stream {
                guard let self else { return }
                await self.route(completion)
            }
        }
    }

    // MARK: - Set-up

    /// Creates the session once (at launch, and when iOS wakes the app for
    /// it). Call `trust` for the saved regia first.
    @discardableResult
    public func activate() -> URLSession {
        lock.withLock {
            if let session { return session }
            let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
            #if os(iOS)
                configuration.sessionSendsLaunchEvents = true
            #endif
            configuration.isDiscretionary = false
            configuration.allowsCellularAccess = false
            configuration.httpMaximumConnectionsPerHost = 4
            configuration.timeoutIntervalForResource = 24 * 60 * 60
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
            configuration.urlCache = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            queue.name = "com.artiomivanov.cutmanai.parts-delegate"
            let made = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
            session = made
            return made
        }
    }

    /// The regia's pin for these addresses (the saved pairing, at launch).
    public func trust(hosts: [String], port: Int, pin: String) {
        lock.withLock {
            for host in hosts { pins[Self.key(host: host, port: port)] = pin }
        }
    }

    /// A transport for one regia: its pin trusted, its completions routed
    /// to it (and those that waited for it handed over).
    public func transport(endpoint: MobileEndpoint, pin: String) -> BackgroundPartTransport {
        trust(hosts: [endpoint.host], port: endpoint.port, pin: pin)
        activate()
        let made = BackgroundPartTransport(endpoint: endpoint, pin: pin, session: self)
        let (handOver, dropped) = lock.withLock { () -> ([BackgroundCompletion], Int) in
            transports.removeAll { $0.value == nil }
            transports.append(WeakTransport(made))
            let mine = waiting.filter { BackgroundTaskTag($0.tag)?.route == made.route }
            // Another route's completions (an earlier regia) are dropped.
            let dropped = waiting.count - mine.count
            waiting = []
            return (mine, dropped)
        }
        for _ in 0..<dropped { tracker.ended() }
        for completion in handOver { events.yield(completion) }
        return made
    }

    // MARK: - BackgroundUploadSession

    public func tasks() async -> [BackgroundTaskInfo] {
        await activate().allTasks
            .filter { $0.state == .running || $0.state == .suspended }
            .map { BackgroundTaskInfo(taskID: $0.taskIdentifier, tag: $0.taskDescription) }
    }

    public func upload(_ request: URLRequest, fromFile fileURL: URL, tag: String) async -> Int? {
        let task = activate().uploadTask(with: request, fromFile: fileURL)
        task.taskDescription = tag
        task.resume()
        return task.taskIdentifier
    }

    public func cancel(_ taskIDs: [Int]) async {
        let ids = Set(taskIDs)
        for task in await activate().allTasks where ids.contains(task.taskIdentifier) {
            task.cancel()
        }
    }

    // MARK: - URLSession delegate (its serial queue)

    public func urlSession(
        _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let space = challenge.protectionSpace
        let key = Self.key(host: space.host, port: space.port)
        guard let pin = lock.withLock({ pins[key] }) else {
            // No regia known at this address: refused, and not called a
            // changed identity (the queue asks the regia, PROTOCOL.md § 1).
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        let decision = PinnedTrustEvaluator(expectedPin: pin).evaluate(
            authenticationMethod: space.authenticationMethod, serverTrust: space.serverTrust)
        lock.withLock {
            if decision.disposition == .useCredential {
                rejectedAt[key] = nil
            } else {
                rejectedAt[key] = Date()
            }
        }
        completionHandler(decision.disposition, decision.credential)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock {
            let id = dataTask.taskIdentifier
            let kept = bodies[id]?.count ?? 0
            guard kept < Self.bodyLimit else { return }
            bodies[id, default: Data()].append(data.prefix(Self.bodyLimit - kept))
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let id = task.taskIdentifier
        let code: URLError.Code? = error.map { ($0 as? URLError)?.code ?? .unknown }
        let completion = lock.withLock { () -> BackgroundCompletion in
            let body = bodies.removeValue(forKey: id) ?? Data()
            var pinRejected = false
            if code == .cancelled, let url = task.originalRequest?.url, let host = url.host, let port = url.port,
                let when = rejectedAt[Self.key(host: host, port: port)]
            {
                pinRejected = Date().timeIntervalSince(when) < Self.rejectionWindow
            }
            return BackgroundCompletion(
                taskID: id, tag: task.taskDescription, httpStatus: (task.response as? HTTPURLResponse)?.statusCode,
                body: body, error: code, pinRejected: pinRejected)
        }
        tracker.began()
        events.yield(completion)
    }

    public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        tracker.eventsFinished()
    }

    // MARK: - Routing

    private func route(_ completion: BackgroundCompletion) async {
        guard let route = BackgroundTaskTag(completion.tag)?.route else {
            tracker.ended()  // not a part of ours
            return
        }
        let (target, kept) = lock.withLock { () -> (BackgroundPartTransport?, Bool) in
            transports.removeAll { $0.value == nil }
            if let found = transports.last(where: { $0.route == route })?.value { return (found, false) }
            guard waiting.count < Self.bufferLimit else { return (nil, false) }
            waiting.append(completion)
            return (nil, true)
        }
        if let target {
            await target.completed(completion)
            tracker.ended()
        } else if !kept {
            tracker.ended()
        }
    }

    static func key(host: String, port: Int) -> String {
        var bare = host.lowercased()
        if bare.hasPrefix("["), bare.hasSuffix("]") { bare = String(bare.dropFirst().dropLast()) }
        return "\(bare)|\(port)"
    }
}
