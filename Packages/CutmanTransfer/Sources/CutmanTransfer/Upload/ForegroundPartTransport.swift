import CutmanProtocol
import Foundation

/// A `PartTransport` for the app in the foreground («modalità serata»): an
/// ordinary pinned `URLSession`, every part started at once. Stopgap until the
/// background `URLSession` transport, which waits for the M0 test on a real
/// iPhone (ARCHITETTURA § 9): when the app is suspended its tasks stop, and
/// `resumeAfterLaunch` / `refresh` resend what the regia is missing.
///
/// NOT yet tried against the real server (its part route answers `501`
/// until the server tasks T16.6-T16.8).
public actor ForegroundPartTransport: PartTransport {
    private let baseURL: URL
    private let session: URLSession
    private let pinDelegate: PinnedSessionDelegate?
    private weak var sink: (any PartEventSink)?
    private var tasks: [Key: Task<Void, Never>] = [:]

    private struct Key: Hashable {
        let uploadID: String
        let index: Int
    }

    /// A transport pinned to `pin` (the QR's `spki`), Wi-Fi only.
    public init(endpoint: MobileEndpoint, pin: String) {
        let delegate = PinnedSessionDelegate(evaluator: PinnedTrustEvaluator(expectedPin: pin))
        let configuration = MobileAPIClient.makeSessionConfiguration()
        // A 64 MiB part on a busy Wi-Fi: minutes, not the 60 s of the API calls.
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 30 * 60
        self.baseURL = endpoint.baseURL
        self.session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        self.pinDelegate = delegate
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
        for part in parts {
            let key = Key(uploadID: part.uploadID, index: part.index)
            guard tasks[key] == nil else { continue }
            tasks[key] = Task { [weak self] in
                guard let self else { return }
                let result = await self.send(part, token: token)
                await self.finish(key, event: PartEvent(uploadID: part.uploadID, index: part.index, result: result))
            }
        }
    }

    public func inFlight(uploadID: String) -> Set<Int> {
        Set(tasks.keys.filter { $0.uploadID == uploadID }.map(\.index))
    }

    public func cancel(uploadID: String) {
        for (key, task) in tasks where key.uploadID == uploadID {
            task.cancel()
            tasks[key] = nil
        }
    }

    private func finish(_ key: Key, event: PartEvent) async {
        // A cancelled part sends no event (the queue asked for it).
        guard tasks.removeValue(forKey: key) != nil else { return }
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

    private func send(_ part: PartUpload, token: Secret) async -> Result<PartReceived, PartFailure> {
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
