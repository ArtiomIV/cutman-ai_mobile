import CutmanProtocol
import Foundation

/// A `PartTransport` for the app in the foreground («modalità serata»): an
/// ordinary pinned `URLSession`, every part started at once. Stopgap until the
/// background `URLSession` transport, which waits for the M0 test on a real
/// iPhone (ARCHITETTURA § 9): when the app is suspended its tasks stop, and
/// `resumeAfterLaunch` / `refresh` resend what the regia is missing.
///
/// Tried against the real server (T16.8, `scripts/mac-test.sh --interop`):
/// the interop suites carry a 20 MiB file through it in 8 MiB parts, on
/// macOS and from the app on the simulator, and compare the delivered file's
/// SHA-256 with the source. Not yet tried on a real iPhone over Wi-Fi.
public actor ForegroundPartTransport: PartTransport {
    private let baseURL: URL
    private let session: URLSession
    private let pinDelegate: PinnedSessionDelegate?
    private weak var sink: (any PartEventSink)?
    private var tasks: [Key: Running] = [:]
    /// Increases with every task: a task's completion counts only while its
    /// generation is still the one in `tasks` (after cancel + start of the
    /// same part, the old task's late end is ignored).
    private var generation: UInt64 = 0
    private var invalidated = false

    private struct Key: Hashable {
        let uploadID: String
        let index: Int
    }

    private struct Running {
        let generation: UInt64
        let epoch: Int
        let task: Task<Void, Never>
    }

    /// A transport pinned to `pin` (the QR's `spki`), Wi-Fi only.
    public init(endpoint: MobileEndpoint, pin: String) {
        let delegate = PinnedSessionDelegate(evaluator: PinnedTrustEvaluator(expectedPin: pin))
        self.baseURL = endpoint.baseURL
        self.session = URLSession(
            configuration: Self.makeSessionConfiguration(), delegate: delegate, delegateQueue: nil)
        self.pinDelegate = delegate
    }

    /// The API's configuration (Wi-Fi only, no cache…) with the parts' own
    /// timeouts and at most 4 connections at once: the regia closes a 17th
    /// connection from one address before TLS (PROTOCOL.md § 1), and the
    /// API calls hold a few more.
    static func makeSessionConfiguration() -> URLSessionConfiguration {
        let configuration = MobileAPIClient.makeSessionConfiguration()
        // A 64 MiB part on a busy Wi-Fi: minutes, not the 60 s of the API calls.
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 30 * 60
        configuration.httpMaximumConnectionsPerHost = 4
        return configuration
    }

    /// NOT pinned: internal, for the tests (a `URLProtocol` stub).
    init(baseURL: URL, configuration: URLSessionConfiguration) {
        self.baseURL = baseURL
        self.session = URLSession(configuration: configuration)
        self.pinDelegate = nil
    }

    deinit {
        session.invalidateAndCancel()
    }

    public func attach(_ sink: any PartEventSink) {
        self.sink = sink
    }

    public func start(_ parts: [PartUpload], token: Secret) {
        guard !invalidated else { return }
        for part in parts {
            let key = Key(uploadID: part.uploadID, index: part.index)
            if let running = tasks[key] {
                // The same opening's part is already on its way; an earlier
                // opening's is replaced (its end sends no event).
                guard running.epoch < part.epoch else { continue }
                running.task.cancel()
            }
            generation += 1
            let mine = generation
            let task = Task { [weak self] in
                guard let self else { return }
                let result = await self.send(part, token: token)
                await self.finish(key, generation: mine, event: PartEvent(part: part, result: result))
            }
            tasks[key] = Running(generation: mine, epoch: part.epoch, task: task)
        }
    }

    public func inFlight(uploadID: String) -> Set<Int> {
        Set(tasks.keys.filter { $0.uploadID == uploadID }.map(\.index))
    }

    public func cancel(uploadID: String) {
        for (key, running) in tasks where key.uploadID == uploadID {
            running.task.cancel()
            tasks[key] = nil
        }
    }

    public func invalidate() {
        guard !invalidated else { return }
        invalidated = true
        sink = nil
        for running in tasks.values { running.task.cancel() }
        tasks = [:]
        // Not `invalidateAndCancel()`: a part task already past its checks
        // would then create its upload on an invalidated session, which
        // raises an Objective-C exception. The tasks are cancelled instead;
        // the session is invalidated when the transport goes (deinit).
        session.getAllTasks { $0.forEach { $0.cancel() } }
    }

    public var isInvalidated: Bool { invalidated }

    private func finish(_ key: Key, generation: UInt64, event: PartEvent) async {
        // A cancelled part, or one replaced by a newer start, sends no event.
        guard tasks[key]?.generation == generation else { return }
        tasks[key] = nil
        await sink?.handle(event)
    }

    /// The request of one part (internal for the tests).
    func makeRequest(_ part: PartUpload, token: Secret) -> URLRequest? {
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

    /// One part's request. An answer the regia gives before reading the
    /// whole body (an error) comes with `Connection: close` and the
    /// connection ends (PROTOCOL.md § 1): when URLSession hands the answer
    /// over it is read and acted on; when the connection just ends, it is a
    /// network error and the queue sends the part again.
    private func send(_ part: PartUpload, token: Secret) async -> Result<PartReceived, PartFailure> {
        guard !invalidated, !Task.isCancelled else { return .failure(.transport(.cancelled)) }
        guard let request = makeRequest(part, token: token) else { return .failure(.fileUnreadable) }
        let size = (try? FileManager.default.attributesOfItem(atPath: part.fileURL.path)[.size] as? Int64) ?? nil
        guard size == part.length else { return .failure(.fileUnreadable) }
        let rejectionsBefore = pinDelegate?.rejectionCount ?? 0
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.upload(for: request, fromFile: part.fileURL)
        } catch {
            let code = (error as? URLError)?.code ?? .unknown
            if let pinDelegate, pinDelegate.rejectionCount > rejectionsBefore {
                return .failure(.serverIdentityMismatch)
            }
            return .failure(.transport(code))
        }
        guard let http = response as? HTTPURLResponse else { return .failure(.invalidResponse) }
        guard (200..<300).contains(http.statusCode) else {
            return .failure(.api(APIError.from(httpStatus: http.statusCode, body: data)))
        }
        guard let received = try? ProtocolJSON.makeDecoder().decode(PartReceived.self, from: data) else {
            return .failure(.invalidResponse)
        }
        return .success(received)
    }
}

/// The protocol's id alphabet (22 base64url characters), for path segments.
enum Base64URLCheck {
    private static let alphabet = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8)

    static func isID(_ text: String) -> Bool {
        text.utf8.count == 22 && text.utf8.allSatisfy { alphabet.contains($0) }
    }
}
