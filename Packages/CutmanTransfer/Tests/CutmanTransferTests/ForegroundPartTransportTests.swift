import CutmanProtocol
import Foundation
import Testing

@testable import CutmanTransfer

/// Answers part PUTs in memory; each test registers its own host.
final class PartStubProtocol: URLProtocol, @unchecked Sendable {
    struct Seen: Sendable {
        let method: String
        let path: String
        let headers: [String: String]
    }

    // @unchecked: the static tables are touched only under `lock`.
    nonisolated(unsafe) private static var replies: [String: (Int, Data, Double)] = [:]
    nonisolated(unsafe) private static var seen: [String: [Seen]] = [:]
    private static let lock = NSLock()

    static func register(host: String, status: Int, body: Data, delay: Double = 0) {
        lock.withLock { replies[host] = (status, body, delay) }
    }

    static func requests(host: String) -> [Seen] {
        lock.withLock { seen[host] ?? [] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host,
            let reply = Self.lock.withLock({ Self.replies[host] })
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        Self.lock.withLock {
            Self.seen[host, default: []].append(
                Seen(method: request.httpMethod ?? "", path: url.path, headers: request.allHTTPHeaderFields ?? [:]))
        }
        let response = HTTPURLResponse(
            url: url, statusCode: reply.0, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        let answer: @Sendable () -> Void = { [client] in
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: reply.1)
            client?.urlProtocolDidFinishLoading(self)
        }
        if reply.2 > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + reply.2) { answer() }
        } else {
            answer()
        }
    }

    override func stopLoading() {}
}

/// Collects the events of a transport.
actor EventCollector: PartEventSink {
    private(set) var events: [PartEvent] = []

    func handle(_ event: PartEvent) {
        events.append(event)
    }

    func waitForEvents(_ count: Int) async -> [PartEvent] {
        for _ in 0..<500 where events.count < count {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return events
    }
}

@Suite("Foreground part transport (pinned URLSession, not tried on the real server)")
struct ForegroundPartTransportTests {
    let folder = TemporaryFolder()
    let uploadID = "3uLvTqFU_bQV6zczkl_1EQ"
    let token = Secret("example-upload-token-resumed-00000000000000")

    private func transport(host: String) -> ForegroundPartTransport {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PartStubProtocol.self]
        return ForegroundPartTransport(baseURL: URL(string: "https://\(host):8711/m/v1")!, configuration: configuration)
    }

    private func part(length: Int = 1000) throws -> PartUpload {
        let data = testBytes(count: length)
        let url = folder.url.appendingPathComponent("part-00003")
        try data.write(to: url)
        return PartUpload(uploadID: uploadID, index: 3, fileURL: url, length: Int64(length), sha256: sha256Hex(data))
    }

    @Test("the request: PUT, raw bytes, the part's hash and length, the upload token")
    func request() async throws {
        let transport = transport(host: "regia-request.test")
        let part = try part()
        let request = try #require(await transport.makeRequest(part, token: token))
        #expect(request.httpMethod == "PUT")
        #expect(request.url?.absoluteString == "https://regia-request.test:8711/m/v1/uploads/\(uploadID)/parts/3")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/octet-stream")
        #expect(request.value(forHTTPHeaderField: "X-Part-SHA256") == part.sha256)
        #expect(request.value(forHTTPHeaderField: "Content-Length") == "1000")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + token.revealed)
        let bad = PartUpload(uploadID: "../../etc", index: 0, fileURL: part.fileURL, length: 1, sha256: part.sha256)
        #expect(await transport.makeRequest(bad, token: token) == nil)
    }

    @Test("a 200 becomes a confirmation event; the part leaves the in-flight set")
    func confirmed() async throws {
        let host = "regia-ok.test"
        PartStubProtocol.register(host: host, status: 200, body: ContractFixtures.data("part_received"))
        let transport = transport(host: host)
        let sink = EventCollector()
        await transport.attach(sink)
        await transport.start([try part()], token: token)
        let events = await sink.waitForEvents(1)
        let event = try #require(events.first)
        #expect(event.index == 3)
        guard case .success(let received) = event.result else {
            Issue.record("expected a confirmation, got \(event.result)")
            return
        }
        #expect(received.status == .receiving)
        #expect(await transport.inFlight(uploadID: uploadID).isEmpty)
        let seen = try #require(PartStubProtocol.requests(host: host).first)
        #expect(seen.method == "PUT")
        #expect(seen.path == "/m/v1/uploads/\(uploadID)/parts/3")
    }

    @Test("an error body becomes the contract's error")
    func refused() async throws {
        let host = "regia-refused.test"
        PartStubProtocol.register(host: host, status: 422, body: ContractFixtures.data("error_checksum_mismatch"))
        let transport = transport(host: host)
        let sink = EventCollector()
        await transport.attach(sink)
        await transport.start([try part()], token: token)
        let event = try #require(await sink.waitForEvents(1).first)
        #expect(event.result == .failure(.api(ContractFixtures.error(.checksumMismatch))))
    }

    @Test("a part file of the wrong length is never sent")
    func wrongLength() async throws {
        let host = "regia-length.test"
        PartStubProtocol.register(host: host, status: 200, body: ContractFixtures.data("part_received"))
        let transport = transport(host: host)
        let sink = EventCollector()
        await transport.attach(sink)
        let good = try part(length: 1000)
        let lying = PartUpload(uploadID: uploadID, index: 3, fileURL: good.fileURL, length: 999, sha256: good.sha256)
        await transport.start([lying], token: token)
        let event = try #require(await sink.waitForEvents(1).first)
        #expect(event.result == .failure(.fileUnreadable))
        #expect(PartStubProtocol.requests(host: host).isEmpty)
    }

    @Test("cancel: no event follows")
    func cancel() async throws {
        let host = "regia-slow.test"
        PartStubProtocol.register(host: host, status: 200, body: ContractFixtures.data("part_received"), delay: 0.5)
        let transport = transport(host: host)
        let sink = EventCollector()
        await transport.attach(sink)
        await transport.start([try part()], token: token)
        await transport.cancel(uploadID: uploadID)
        #expect(await transport.inFlight(uploadID: uploadID).isEmpty)
        try await Task.sleep(for: .milliseconds(900))
        #expect(await sink.events.isEmpty)
    }
}
