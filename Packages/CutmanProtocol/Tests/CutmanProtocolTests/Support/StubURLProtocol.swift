import Foundation

@testable import CutmanProtocol

/// A fake regia for `MobileAPIClient` tests: answers requests in memory.
///
/// Each test gets its own host name (`StubServer.make()`), so tests running
/// in parallel never see each other's handler or requests.
final class StubURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host, let server = StubServer.registry.server(for: host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        // URLSession moves the body into a stream before the protocol sees it.
        let body = request.httpBody ?? request.httpBodyStream.map(Self.read)
        let recorded = RecordedRequest(
            method: request.httpMethod ?? "GET", path: url.path, headers: request.allHTTPHeaderFields ?? [:], body: body)
        server.record(recorded)
        switch server.handler(recorded) {
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: error)
        case .success(let reply):
            let response = HTTPURLResponse(
                url: url, statusCode: reply.status, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": reply.contentType])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: reply.body)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

struct RecordedRequest: Sendable {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data?

    func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

struct StubReply: Sendable {
    var status: Int
    var body: Data
    var contentType = "application/json"
}

final class StubServer: @unchecked Sendable {
    // @unchecked: `requests` is only touched under `lock`; `handler` is set once.
    typealias Handler = @Sendable (RecordedRequest) -> Result<StubReply, URLError>

    let host: String
    let handler: Handler
    private let lock = NSLock()
    private var requests: [RecordedRequest] = []

    private init(host: String, handler: @escaping Handler) {
        self.host = host
        self.handler = handler
    }

    var recorded: [RecordedRequest] { lock.withLock { requests } }

    func record(_ request: RecordedRequest) {
        lock.withLock { requests.append(request) }
    }

    /// A server on a fresh host name, and a client pointed at it.
    static func make(_ handler: @escaping Handler) -> (StubServer, MobileAPIClient) {
        let host = "regia-\(UUID().uuidString.lowercased()).test"
        let server = StubServer(host: host, handler: handler)
        registry.add(server)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let endpoint = MobileEndpoint(host: host, port: 8711)!
        let client = MobileAPIClient(baseURL: endpoint.baseURL, session: URLSession(configuration: configuration))
        return (server, client)
    }

    static let registry = Registry()

    final class Registry: @unchecked Sendable {
        // @unchecked: `servers` is only touched under `lock`.
        private let lock = NSLock()
        private var servers: [String: StubServer] = [:]

        func add(_ server: StubServer) {
            lock.withLock { servers[server.host] = server }
        }

        func server(for host: String) -> StubServer? {
            lock.withLock { servers[host] }
        }
    }
}

/// Reply helpers, usable as `.fixture(…)` where a handler result is expected.
extension Result where Success == StubReply, Failure == URLError {
    static func fixture(_ name: String, status: Int = 200) -> Result<StubReply, URLError> {
        guard let data = try? TestResources.fixture(name) else { return .failure(URLError(.fileDoesNotExist)) }
        return .success(StubReply(status: status, body: data))
    }

    static func json(_ text: String, status: Int) -> Result<StubReply, URLError> {
        .success(StubReply(status: status, body: Data(text.utf8)))
    }
}
