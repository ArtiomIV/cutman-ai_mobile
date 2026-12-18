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
        /// The body as the server would read it (from the upload stream).
        let body: Data?
    }

    // @unchecked: the static tables are touched only under `lock`.
    nonisolated(unsafe) private static var replies: [String: (Int, Data, Double)] = [:]
    nonisolated(unsafe) private static var seen: [String: [Seen]] = [:]
    nonisolated(unsafe) private static var failures: [String: URLError.Code] = [:]
    private static let lock = NSLock()

    static func register(host: String, status: Int, body: Data, delay: Double = 0) {
        lock.withLock { replies[host] = (status, body, delay) }
    }

    /// Every request to `host` ends with `code`, no answer (e.g. the regia
    /// closed the connection while the body was still being sent).
    static func register(host: String, failure code: URLError.Code) {
        lock.withLock { failures[host] = code }
    }

    static func requests(host: String) -> [Seen] {
        lock.withLock { seen[host] ?? [] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if let host = request.url?.host, let code = Self.lock.withLock({ Self.failures[host] }) {
            client?.urlProtocol(self, didFailWithError: URLError(code))
            return
        }
        guard let url = request.url, let host = url.host,
            let reply = Self.lock.withLock({ Self.replies[host] })
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let body = request.httpBody ?? request.httpBodyStream.map(Self.readAll)
        Self.lock.withLock {
            Self.seen[host, default: []].append(
                Seen(
                    method: request.httpMethod ?? "", path: url.path, headers: request.allHTTPHeaderFields ?? [:],
                    body: body))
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

    private static func readAll(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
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

@Suite("Foreground part transport (pinned URLSession, against a stub; the real regia: InteropTransferTests)")
struct ForegroundPartTransportTests {
    static let itemID = UUID()

    let folder = TemporaryFolder()
    let uploadID = "3uLvTqFU_bQV6zczkl_1EQ"
    let token = Secret("example-upload-token-resumed-00000000000000")

    private func transport(host: String) -> ForegroundPartTransport {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PartStubProtocol.self]
        return ForegroundPartTransport(baseURL: URL(string: "https://\(host):8711/m/v1")!, configuration: configuration)
    }

    private func part(length: Int = 1000, index: Int = 3, epoch: Int = 1) throws -> PartUpload {
        let data = testBytes(count: length, seed: UInt64(index))
        let url = folder.url.appendingPathComponent(String(format: "part-%05d", index))
        try data.write(to: url)
        return PartUpload(
            itemID: Self.itemID, epoch: epoch, uploadID: uploadID, index: index, fileURL: url, length: Int64(length),
            sha256: sha256Hex(data))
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
        let bad = PartUpload(
            itemID: Self.itemID, epoch: 1, uploadID: "../../etc", index: 0, fileURL: part.fileURL, length: 1,
            sha256: part.sha256)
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
        #expect(event.itemID == Self.itemID && event.epoch == 1, "the event names the item and the opening")
        guard case .success(let received) = event.result else {
            Issue.record("expected a confirmation, got \(event.result)")
            return
        }
        #expect(received.status == .receiving)
        #expect(await transport.inFlight(uploadID: uploadID).isEmpty)
        let requests = PartStubProtocol.requests(host: host)
        #expect(requests.count == 1)
        let seen = try #require(requests.first)
        #expect(seen.method == "PUT")
        #expect(seen.path == "/m/v1/uploads/\(uploadID)/parts/3")
        #expect(seen.headers["Authorization"] == "Bearer " + token.revealed)
        #expect(seen.headers["X-Part-SHA256"] == sha256Hex(testBytes(count: 1000, seed: 3)))
        #expect(seen.headers["Content-Length"] == "1000")
        #expect(seen.headers["Content-Type"] == "application/octet-stream")
        #expect(seen.body == testBytes(count: 1000, seed: 3), "the part file's bytes, nothing else")
    }

    @Test("several parts at once: one request and one confirmation each, with its own bytes")
    func severalParts() async throws {
        let host = "regia-many.test"
        PartStubProtocol.register(host: host, status: 200, body: ContractFixtures.data("part_received"))
        let transport = transport(host: host)
        let sink = EventCollector()
        await transport.attach(sink)
        let parts = try (0..<3).map { try part(length: 1000 + $0, index: $0) }
        await transport.start(parts, token: token)
        let events = await sink.waitForEvents(3)
        #expect(events.count == 3)
        #expect(Set(events.map(\.index)) == [0, 1, 2])
        #expect(events.allSatisfy { if case .success = $0.result { true } else { false } })
        #expect(await transport.inFlight(uploadID: uploadID).isEmpty)
        let requests = PartStubProtocol.requests(host: host)
        #expect(requests.count == 3)
        for part in parts {
            let seen = try #require(requests.first { $0.path == "/m/v1/uploads/\(uploadID)/parts/\(part.index)" })
            #expect(seen.headers["X-Part-SHA256"] == part.sha256)
            #expect(seen.headers["Content-Length"] == String(part.length))
            #expect(seen.body == (try Data(contentsOf: part.fileURL)))
        }
    }

    @Test("cancel then start the same part again: the old task's end is ignored, the new one reports")
    func restartIgnoresTheOldTask() async throws {
        let host = "regia-restart.test"
        PartStubProtocol.register(host: host, status: 200, body: ContractFixtures.data("part_received"), delay: 0.3)
        let transport = transport(host: host)
        let sink = EventCollector()
        await transport.attach(sink)
        let part = try part()
        await transport.start([part], token: token)
        await transport.cancel(uploadID: uploadID)
        await transport.start([part], token: token)
        #expect(await transport.inFlight(uploadID: uploadID) == [3])
        let events = await sink.waitForEvents(1)
        try await Task.sleep(for: .milliseconds(300))
        #expect(await sink.events.count == 1, "exactly one event: the new task's")
        let event = try #require(events.first)
        guard case .success = event.result else {
            Issue.record("the old task's cancellation leaked: \(event.result)")
            return
        }
        #expect(await transport.inFlight(uploadID: uploadID).isEmpty)
    }

    @Test("invalidate (the pairing changed): parts in flight end silently, a later start sends nothing")
    func invalidateStopsEverything() async throws {
        let host = "regia-invalidate.test"
        PartStubProtocol.register(host: host, status: 200, body: ContractFixtures.data("part_received"), delay: 0.3)
        let transport = transport(host: host)
        let sink = EventCollector()
        await transport.attach(sink)
        await transport.start([try part(index: 1)], token: token)
        await transport.invalidate()
        #expect(await transport.isInvalidated)
        #expect(await transport.inFlight(uploadID: uploadID).isEmpty)
        await transport.start([try part(index: 2)], token: token)
        #expect(await transport.inFlight(uploadID: uploadID).isEmpty, "nothing starts after invalidate")
        try await Task.sleep(for: .milliseconds(500))
        #expect(await sink.events.isEmpty, "no event reaches the old queue")
        #expect(
            !PartStubProtocol.requests(host: host).contains { $0.path.hasSuffix("/parts/2") },
            "the part started after invalidate never reaches the regia")
    }

    @Test("start twice for the same opening: one request; a newer opening's part replaces the old one")
    func startIsIdempotentPerEpoch() async throws {
        let host = "regia-epoch.test"
        PartStubProtocol.register(host: host, status: 200, body: ContractFixtures.data("part_received"), delay: 0.3)
        let transport = transport(host: host)
        let sink = EventCollector()
        await transport.attach(sink)
        let first = try part(epoch: 1)
        await transport.start([first], token: token)
        await transport.start([first], token: token)
        await transport.start([try part(epoch: 2)], token: token)
        await transport.start([first], token: token)  // an earlier opening's start, late: ignored
        #expect(await transport.inFlight(uploadID: uploadID) == [3])
        let events = await sink.waitForEvents(1)
        try await Task.sleep(for: .milliseconds(400))
        #expect(await sink.events.count == 1, "one event, the newest opening's")
        #expect(events.first?.epoch == 2)
        #expect(PartStubProtocol.requests(host: host).count <= 2, "the same opening's part never went twice")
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

    @Test("the connection dropped while the part was being sent, no answer: a network error (the queue resends)")
    func droppedMidSend() async throws {
        let host = "regia-dropped.test"
        PartStubProtocol.register(host: host, failure: .networkConnectionLost)
        let transport = transport(host: host)
        let sink = EventCollector()
        await transport.attach(sink)
        await transport.start([try part()], token: token)
        let event = try #require(await sink.waitForEvents(1).first)
        #expect(event.result == .failure(.transport(.networkConnectionLost)))
        #expect(await transport.inFlight(uploadID: uploadID).isEmpty)
    }

    @Test("a phone keeps few connections to the regia (PROTOCOL.md § 1: 16 per address)")
    func fewConnections() {
        let configuration = ForegroundPartTransport.makeSessionConfiguration()
        #expect(configuration.httpMaximumConnectionsPerHost == 4)
        #expect(!configuration.allowsCellularAccess)
        #expect(
            configuration.httpMaximumConnectionsPerHost
                + MobileAPIClient.makeSessionConfiguration().httpMaximumConnectionsPerHost <= 8,
            "parts and API calls together stay at half the regia's limit per address")
    }

    @Test("a part file of the wrong length is never sent")
    func wrongLength() async throws {
        let host = "regia-length.test"
        PartStubProtocol.register(host: host, status: 200, body: ContractFixtures.data("part_received"))
        let transport = transport(host: host)
        let sink = EventCollector()
        await transport.attach(sink)
        let good = try part(length: 1000)
        let lying = PartUpload(
            itemID: Self.itemID, epoch: 1, uploadID: uploadID, index: 3, fileURL: good.fileURL, length: 999,
            sha256: good.sha256)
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
