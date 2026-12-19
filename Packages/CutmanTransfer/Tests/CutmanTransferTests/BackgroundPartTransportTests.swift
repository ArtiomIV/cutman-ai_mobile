import CutmanProtocol
import Foundation
import Testing

@testable import CutmanTransfer

/// The background session as the tests drive it: tasks are numbers, and a
/// test ends one with `finish`.
actor FakeBackgroundSession: BackgroundUploadSession {
    struct Upload: Sendable {
        let taskID: Int
        let request: URLRequest
        let fileURL: URL
        let tag: String
    }

    private(set) var running: [Int: String] = [:]
    private(set) var uploads: [Upload] = []
    private(set) var cancelled: [Int] = []
    private(set) var listings = 0
    private var nextID: Int
    var refuseUploads = false

    init(existing: [BackgroundTaskInfo] = [], firstID: Int = 100) {
        for task in existing { running[task.taskID] = task.tag }
        nextID = firstID
    }

    func tasks() async -> [BackgroundTaskInfo] {
        listings += 1
        return running.map { BackgroundTaskInfo(taskID: $0.key, tag: $0.value) }.sorted { $0.taskID < $1.taskID }
    }

    func upload(_ request: URLRequest, fromFile fileURL: URL, tag: String) async -> Int? {
        guard !refuseUploads else { return nil }
        let id = nextID
        nextID += 1
        running[id] = tag
        uploads.append(Upload(taskID: id, request: request, fileURL: fileURL, tag: tag))
        return id
    }

    func cancel(_ taskIDs: [Int]) async {
        for id in taskIDs { running[id] = nil }
        cancelled += taskIDs
    }

    func setRefuseUploads(_ refuse: Bool) {
        refuseUploads = refuse
    }

    /// Ends a task the way iOS would, and returns what the delegate reports.
    func finish(
        _ taskID: Int, status: Int? = 200, body: Data = ContractFixtures.data("part_received"),
        error: URLError.Code? = nil, pinRejected: Bool = false
    ) -> BackgroundCompletion {
        let tag = running.removeValue(forKey: taskID)
        return BackgroundCompletion(
            taskID: taskID, tag: tag, httpStatus: status, body: body, error: error, pinRejected: pinRejected)
    }
}

@Suite("Background part transport (a fake session; the real one only runs in the app)")
struct BackgroundPartTransportTests {
    static let itemID = UUID(uuidString: "7D3B1A52-0C2E-4F57-9E61-2A8C3E5F7B90")!
    static let route = "0123456789abcdef"
    static let otherRoute = "fedcba9876543210"

    let folder = TemporaryFolder()
    let uploadID = "3uLvTqFU_bQV6zczkl_1EQ"
    let token = Secret("example-upload-token-resumed-00000000000000")
    let baseURL = URL(string: "https://192.168.1.10:8711/m/v1")!

    private func part(index: Int = 3, epoch: Int = 1, length: Int = 1000) throws -> PartUpload {
        let data = testBytes(count: length, seed: UInt64(index))
        let url = folder.url.appendingPathComponent(String(format: "part-%05d-%d", index, epoch))
        try data.write(to: url)
        return PartUpload(
            itemID: Self.itemID, epoch: epoch, uploadID: uploadID, index: index, fileURL: url, length: Int64(length),
            sha256: sha256Hex(data))
    }

    private func tag(index: Int, epoch: Int = 1, route: String = Self.route) -> String {
        BackgroundTaskTag(itemID: Self.itemID, epoch: epoch, uploadID: uploadID, index: index, route: route).text
    }

    private func transport(_ session: FakeBackgroundSession) -> BackgroundPartTransport {
        BackgroundPartTransport(baseURL: baseURL, route: Self.route, session: session)
    }

    // MARK: the tag

    @Test("the tag goes through text and back; anything else is not ours")
    func tagRoundTrip() throws {
        let tag = BackgroundTaskTag(itemID: Self.itemID, epoch: 4, uploadID: uploadID, index: 12, route: Self.route)
        #expect(tag.text == "cm1|\(Self.itemID.uuidString)|4|\(uploadID)|12|\(Self.route)")
        #expect(BackgroundTaskTag(tag.text) == tag)
        let refused: [String?] = [
            nil, "", "cm1", "cm2|\(Self.itemID.uuidString)|4|\(uploadID)|12|\(Self.route)",
            "cm1|not-a-uuid|4|\(uploadID)|12|\(Self.route)",
            "cm1|\(Self.itemID.uuidString)|-1|\(uploadID)|12|\(Self.route)",
            "cm1|\(Self.itemID.uuidString)|4|../../etc|12|\(Self.route)",
            "cm1|\(Self.itemID.uuidString)|4|\(uploadID)|-2|\(Self.route)",
            "cm1|\(Self.itemID.uuidString)|4|\(uploadID)|12|0123456789ABCDEF",
            "cm1|\(Self.itemID.uuidString)|4|\(uploadID)|12|0123",
            "cm1|\(Self.itemID.uuidString)|4|\(uploadID)|12|\(Self.route)|extra",
            String(repeating: "x", count: 300),
        ]
        for text in refused {
            #expect(BackgroundTaskTag(text) == nil, "refused: \(text ?? "nil")")
        }
    }

    @Test("the route: 16 hex digits, different for another address or another pin")
    func route() throws {
        let one = try #require(MobileEndpoint(host: "192.168.1.10", port: 8711))
        let two = try #require(MobileEndpoint(host: "192.168.137.1", port: 8711))
        let pin = String(repeating: "A", count: 43)
        let route = BackgroundTaskTag.route(endpoint: one, pin: pin)
        #expect(route.count == 16)
        #expect(route.allSatisfy { $0.isHexDigit && !$0.isUppercase })
        #expect(route == BackgroundTaskTag.route(endpoint: one, pin: pin))
        #expect(route != BackgroundTaskTag.route(endpoint: two, pin: pin))
        #expect(route != BackgroundTaskTag.route(endpoint: one, pin: String(repeating: "B", count: 43)))
        #expect(!route.contains(pin.prefix(8)), "the pin itself never shows in the description")
    }

    // MARK: the completion

    @Test("how a task's end becomes the part's result")
    func completionMapping() throws {
        func result(status: Int?, body: Data = ContractFixtures.data("part_received"), error: URLError.Code? = nil,
            pin: Bool = false) -> Result<PartReceived, PartFailure> {
            BackgroundCompletion(taskID: 1, tag: nil, httpStatus: status, body: body, error: error, pinRejected: pin)
                .result
        }
        guard case .success(let received) = result(status: 200) else {
            Issue.record("a 200 with the contract's body is a confirmation")
            return
        }
        #expect(received.status == .receiving)
        #expect(
            result(status: 200, error: .backgroundSessionWasDisconnected)
                == .failure(.transport(.backgroundSessionWasDisconnected)),
            "-997 with a 200: still a network error, the queue asks before resending (§ 1)")
        #expect(result(status: nil, error: .cancelled) == .failure(.transport(.cancelled)), "-999 after a force-quit")
        #expect(result(status: nil, error: .cancelled, pin: true) == .failure(.serverIdentityMismatch))
        #expect(result(status: nil) == .failure(.invalidResponse))
        #expect(result(status: 200, body: Data("{}".utf8)) == .failure(.invalidResponse))
        #expect(
            result(status: 422, body: ContractFixtures.data("error_checksum_mismatch"))
                == .failure(.api(ContractFixtures.error(.checksumMismatch))))
    }

    // MARK: the transport

    @Test("start: one task per part, the request and the tag the part needs; an end becomes the part's event")
    func startAndFinish() async throws {
        let session = FakeBackgroundSession()
        let transport = transport(session)
        let sink = EventCollector()
        await transport.attach(sink)
        let parts = try [part(index: 0), part(index: 1)]
        await transport.start(parts, token: token)
        let uploads = await session.uploads
        #expect(uploads.count == 2)
        let first = try #require(uploads.first)
        #expect(first.request.httpMethod == "PUT")
        #expect(first.request.url?.absoluteString == "\(baseURL.absoluteString)/uploads/\(uploadID)/parts/0")
        #expect(first.request.value(forHTTPHeaderField: "X-Part-SHA256") == parts[0].sha256)
        #expect(first.request.value(forHTTPHeaderField: "Authorization") == "Bearer " + token.revealed)
        #expect(first.fileURL == parts[0].fileURL)
        #expect(first.tag == tag(index: 0))
        #expect(!first.tag.contains(token.revealed), "the token never goes in the description")
        #expect(await transport.inFlight(uploadID: uploadID) == [0, 1])

        await transport.completed(await session.finish(first.taskID))
        let events = await sink.waitForEvents(1)
        let event = try #require(events.first)
        #expect(event.itemID == Self.itemID && event.epoch == 1 && event.index == 0)
        guard case .success = event.result else {
            Issue.record("expected a confirmation, got \(event.result)")
            return
        }
        #expect(await transport.inFlight(uploadID: uploadID) == [1])
    }

    @Test("a relaunch: the tasks iOS still holds are in flight, and are never started twice")
    func relaunchKeepsTheTasks() async throws {
        let session = FakeBackgroundSession(existing: [
            BackgroundTaskInfo(taskID: 7, tag: tag(index: 0)),
            BackgroundTaskInfo(taskID: 8, tag: tag(index: 1)),
        ])
        let transport = transport(session)
        let sink = EventCollector()
        await transport.attach(sink)
        #expect(await transport.inFlight(uploadID: uploadID) == [0, 1])
        await transport.start([try part(index: 0), try part(index: 1), try part(index: 2)], token: token)
        #expect(await session.uploads.map(\.tag) == [tag(index: 2)], "only the part iOS did not hold")
        #expect(await session.listings == 1, "the session is listed once")

        await transport.completed(await session.finish(8, status: nil, error: .networkConnectionLost))
        let event = try #require(await sink.waitForEvents(1).first)
        #expect(event.index == 1 && event.result == .failure(.transport(.networkConnectionLost)))
        #expect(await transport.inFlight(uploadID: uploadID) == [0, 2])
    }

    @Test("a task listed as running and ended before the listing was read does not stay in flight")
    func completionBeforeTheListing() async throws {
        let session = FakeBackgroundSession(existing: [BackgroundTaskInfo(taskID: 7, tag: tag(index: 0))])
        let transport = transport(session)
        let sink = EventCollector()
        await transport.attach(sink)
        // The first call the transport sees is the completion.
        await transport.completed(await session.finish(7))
        #expect(await sink.waitForEvents(1).count == 1)
        #expect(await transport.inFlight(uploadID: uploadID).isEmpty)
    }

    @Test("an earlier regia's tasks are cancelled at the first listing, and their ends say nothing")
    func foreignRouteCancelled() async throws {
        let session = FakeBackgroundSession(existing: [
            BackgroundTaskInfo(taskID: 5, tag: tag(index: 0, route: Self.otherRoute)),
            BackgroundTaskInfo(taskID: 6, tag: "something else"),
            BackgroundTaskInfo(taskID: 7, tag: nil),
        ])
        let transport = transport(session)
        let sink = EventCollector()
        await transport.attach(sink)
        #expect(await transport.inFlight(uploadID: uploadID).isEmpty)
        #expect(await session.cancelled == [5], "only a task of ours with another route; unknown tasks are left alone")
        await transport.completed(BackgroundCompletion(
            taskID: 5, tag: tag(index: 0, route: Self.otherRoute), httpStatus: nil, body: Data(), error: .cancelled,
            pinRejected: false))
        await transport.completed(BackgroundCompletion(
            taskID: 6, tag: "something else", httpStatus: 200, body: Data(), error: nil, pinRejected: false))
        try await Task.sleep(for: .milliseconds(100))
        #expect(await sink.events.isEmpty)
    }

    @Test("cancel: the session's tasks go, and their -999 ends are not events")
    func cancelIsSilent() async throws {
        let session = FakeBackgroundSession()
        let transport = transport(session)
        let sink = EventCollector()
        await transport.attach(sink)
        await transport.start([try part(index: 0), try part(index: 1)], token: token)
        let ids = await session.uploads.map(\.taskID)
        await transport.cancel(uploadID: uploadID)
        #expect(Set(await session.cancelled) == Set(ids))
        #expect(await transport.inFlight(uploadID: uploadID).isEmpty)
        for id in ids {
            await transport.completed(BackgroundCompletion(
                taskID: id, tag: tag(index: id - ids[0]), httpStatus: nil, body: Data(), error: .cancelled,
                pinRejected: false))
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(await sink.events.isEmpty)
    }

    @Test("cancelled tasks whose end never comes are not remembered for ever")
    func cancelledMemoryBounded() async throws {
        let session = FakeBackgroundSession()
        let clock = MovableClock()
        let transport = BackgroundPartTransport(
            baseURL: baseURL, route: Self.route, session: session, now: { clock.now })
        await transport.start([try part(index: 0), try part(index: 1)], token: token)
        await transport.cancel(uploadID: uploadID)
        #expect(await transport.cancelledCount == 2)
        // The session dropped their ends (another route took them): never
        // reported here. Later cancels forget them once they are old.
        clock.advance(BackgroundPartTransport.cancelledMemory + 1)
        await transport.start([try part(index: 2)], token: token)
        await transport.cancel(uploadID: uploadID)
        #expect(await transport.cancelledCount == 1, "only the recent one")
    }

    @Test("start twice for one opening: one task; a newer opening replaces it, the old end is silent")
    func epochs() async throws {
        let session = FakeBackgroundSession()
        let transport = transport(session)
        let sink = EventCollector()
        await transport.attach(sink)
        let first = try part(epoch: 1)
        await transport.start([first], token: token)
        await transport.start([first], token: token)
        #expect(await session.uploads.count == 1)
        await transport.start([try part(epoch: 2)], token: token)
        await transport.start([first], token: token)  // an earlier opening, late: ignored
        let uploads = await session.uploads
        #expect(uploads.count == 2)
        #expect(await session.cancelled == [uploads[0].taskID])
        await transport.completed(BackgroundCompletion(
            taskID: uploads[0].taskID, tag: uploads[0].tag, httpStatus: nil, body: Data(), error: .cancelled,
            pinRejected: false))
        await transport.completed(await session.finish(uploads[1].taskID))
        let events = await sink.waitForEvents(1)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await sink.events.count == 1)
        #expect(events.first?.epoch == 2)
    }

    @Test("an older opening's task that iOS still holds after a relaunch: its end says nothing")
    func olderOpeningAfterRelaunch() async throws {
        let session = FakeBackgroundSession(existing: [BackgroundTaskInfo(taskID: 7, tag: tag(index: 3, epoch: 1))])
        let transport = transport(session)
        let sink = EventCollector()
        await transport.attach(sink)
        await transport.start([try part(index: 3, epoch: 2)], token: token)
        #expect(await session.cancelled == [7])
        #expect(await session.uploads.count == 1)
        await transport.completed(BackgroundCompletion(
            taskID: 7, tag: tag(index: 3, epoch: 1), httpStatus: 200, body: ContractFixtures.data("part_received"),
            error: nil, pinRejected: false))
        try await Task.sleep(for: .milliseconds(100))
        #expect(await sink.events.isEmpty)
        #expect(await transport.inFlight(uploadID: uploadID) == [3])
    }

    @Test("a background launch: ends before the queue attaches are kept and handed over")
    func earlyEvents() async throws {
        let session = FakeBackgroundSession(existing: [
            BackgroundTaskInfo(taskID: 7, tag: tag(index: 0)), BackgroundTaskInfo(taskID: 8, tag: tag(index: 1)),
        ])
        let transport = transport(session)
        await transport.completed(await session.finish(7))
        await transport.completed(await session.finish(8, status: 422, body: ContractFixtures.data("error_checksum_mismatch")))
        let sink = EventCollector()
        await transport.attach(sink)
        let events = await sink.waitForEvents(2)
        #expect(events.map(\.index) == [0, 1], "in order")
        #expect(events.last?.result == .failure(.api(ContractFixtures.error(.checksumMismatch))))
    }

    @Test("invalidate: every task cancelled, no event after, nothing starts")
    func invalidate() async throws {
        let session = FakeBackgroundSession()
        let transport = transport(session)
        let sink = EventCollector()
        await transport.attach(sink)
        await transport.start([try part(index: 0)], token: token)
        let id = try #require(await session.uploads.first?.taskID)
        await transport.invalidate()
        #expect(await transport.isInvalidated)
        #expect(await session.cancelled == [id])
        await transport.start([try part(index: 1)], token: token)
        #expect(await session.uploads.count == 1)
        await transport.completed(await session.finish(id))
        try await Task.sleep(for: .milliseconds(100))
        #expect(await sink.events.isEmpty)
    }

    @Test("a part file of the wrong length, or a session that makes no task: an event, nothing in flight")
    func refusals() async throws {
        let session = FakeBackgroundSession()
        let transport = transport(session)
        let sink = EventCollector()
        await transport.attach(sink)
        let good = try part(index: 0)
        let lying = PartUpload(
            itemID: Self.itemID, epoch: 1, uploadID: uploadID, index: 0, fileURL: good.fileURL, length: 999,
            sha256: good.sha256)
        await transport.start([lying], token: token)
        #expect(await session.uploads.isEmpty)
        await session.setRefuseUploads(true)
        await transport.start([try part(index: 1)], token: token)
        let events = await sink.waitForEvents(2)
        #expect(events.first { $0.index == 0 }?.result == .failure(.fileUnreadable))
        #expect(events.first { $0.index == 1 }?.result == .failure(.transport(.cannotCreateFile)))
        #expect(await transport.inFlight(uploadID: uploadID).isEmpty)
    }

    @Test("the pin refused during a task: the regia's identity, not a network error")
    func pinRejected() async throws {
        let session = FakeBackgroundSession()
        let transport = transport(session)
        let sink = EventCollector()
        await transport.attach(sink)
        await transport.start([try part()], token: token)
        let id = try #require(await session.uploads.first?.taskID)
        await transport.completed(await session.finish(id, status: nil, error: .cancelled, pinRejected: true))
        #expect(await sink.waitForEvents(1).first?.result == .failure(.serverIdentityMismatch))
    }

    // MARK: the completion handlers

    @Test("the handlers fire once iOS has delivered everything AND every event is handled")
    func tracker() {
        let tracker = BackgroundEventsTracker()
        let fired = Counter()
        tracker.add { fired.bump() }
        tracker.add { fired.bump() }
        tracker.began()
        tracker.eventsFinished()
        #expect(fired.value == 0, "an event is still being handled")
        tracker.began()
        tracker.ended()
        #expect(fired.value == 0)
        tracker.ended()
        #expect(fired.value == 2, "both handlers (iOS may call handleEvents more than once)")
        #expect(tracker.waitingHandlers == 0)
        tracker.ended()
        #expect(fired.value == 2, "a handler fires once")
    }

    @Test("events handled before iOS has finished delivering: the handler waits for the end")
    func trackerWaitsForTheEnd() {
        let tracker = BackgroundEventsTracker()
        let fired = Counter()
        tracker.add { fired.bump() }
        tracker.began()
        tracker.ended()
        #expect(fired.value == 0)
        tracker.eventsFinished()
        #expect(fired.value == 1)
    }

    @Test("a completion the session says is the same regia (another of its addresses) is an event")
    func sameRegiaOtherAddress() async throws {
        let session = FakeBackgroundSession()
        let transport = transport(session)
        let sink = EventCollector()
        await transport.attach(sink)
        let completion = BackgroundCompletion(
            taskID: 9, tag: tag(index: 0, route: Self.otherRoute), httpStatus: 200,
            body: ContractFixtures.data("part_received"), error: nil, pinRejected: false)
        await transport.completed(completion)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await sink.events.isEmpty, "another route alone: not ours")
        await transport.completed(completion, sameRegia: true)
        let event = try #require(await sink.waitForEvents(1).first)
        #expect(event.index == 0)
    }

    // MARK: - The session's routes (BackgroundRoutes)

    private static let pinA = "sha256/" + String(repeating: "A", count: 43) + "="
    private static let pinB = "sha256/" + String(repeating: "B", count: 43) + "="

    private static func route(_ host: String, _ pin: String) -> String {
        BackgroundTaskTag.route(endpoint: MobileEndpoint(host: host, port: 8711)!, pin: pin)
    }

    @Test("the pin is the trusted regia's at its addresses only; another regia replaces it")
    func routesPinReplaced() {
        var routes = BackgroundRoutes()
        #expect(routes.pin(host: "192.168.1.10", port: 8711) == nil, "nothing trusted: refused")
        routes.trust(hosts: ["192.168.1.10", "10.0.0.5"], port: 8711, pin: Self.pinA)
        #expect(routes.pin(host: "192.168.1.10", port: 8711) == Self.pinA)
        #expect(routes.pin(host: "10.0.0.5", port: 8711) == Self.pinA)
        #expect(routes.pin(host: "192.168.1.10", port: 8712) == nil)
        #expect(routes.isOurs(route: Self.route("10.0.0.5", Self.pinA)))
        // The same regia at one more address: added.
        routes.trust(hosts: ["172.20.10.1"], port: 8711, pin: Self.pinA)
        #expect(routes.pin(host: "192.168.1.10", port: 8711) == Self.pinA)
        // Another regia at the same address: the earlier one is forgotten.
        routes.trust(hosts: ["192.168.1.10"], port: 8711, pin: Self.pinB)
        #expect(routes.pin(host: "192.168.1.10", port: 8711) == Self.pinB)
        #expect(routes.pin(host: "10.0.0.5", port: 8711) == nil)
        #expect(!routes.isOurs(route: Self.route("192.168.1.10", Self.pinA)), "its restored tasks are cancelled")
        #expect(routes.isOurs(route: Self.route("192.168.1.10", Self.pinB)))
    }

    @Test("completions: own transport, the same regia's after a failover, wait for it, or dropped at once")
    func routesDecide() {
        var routes = BackgroundRoutes()
        routes.trust(hosts: ["192.168.1.10", "10.0.0.5"], port: 8711, pin: Self.pinA)
        let first = Self.route("192.168.1.10", Self.pinA)
        let second = Self.route("10.0.0.5", Self.pinA)
        let foreign = Self.route("192.168.1.10", Self.pinB)
        #expect(routes.decide(route: first, transports: []) == .wait, "a background launch: wait for the transport")
        #expect(routes.decide(route: foreign, transports: []) == .drop, "another regia's: never buffered")
        #expect(routes.decide(route: nil, transports: []) == .drop)
        let afterFailover = [(route: second, pin: Self.pinA)]
        #expect(routes.decide(route: second, transports: afterFailover) == .deliver(0))
        #expect(routes.decide(route: first, transports: afterFailover) == .deliver(0), "the same regia's transport")
        #expect(routes.decide(route: foreign, transports: afterFailover) == .drop)
        let both = [(route: first, pin: Self.pinA), (route: second, pin: Self.pinA)]
        #expect(routes.decide(route: first, transports: both) == .deliver(0), "its own route first")
    }

    @Test("iOS said it finished before the handler came: the handler fires at once")
    func trackerLateHandler() {
        let tracker = BackgroundEventsTracker()
        let fired = Counter()
        tracker.eventsFinished()
        tracker.add { fired.bump() }
        #expect(fired.value == 1)
        tracker.add { fired.bump() }
        #expect(fired.value == 1, "the next one waits for the next end")
        tracker.eventsFinished()
        #expect(fired.value == 2)
    }

    @Test("one wake-up's bound never fires a later wake-up's handler")
    func trackerBoundPerWake() {
        let tracker = BackgroundEventsTracker()
        let first = Counter()
        let second = Counter()
        tracker.began()
        let ticket = tracker.add { first.bump() }
        tracker.add { second.bump() }
        tracker.fire(through: ticket)
        #expect(first.value == 1 && second.value == 0)
        tracker.eventsFinished()
        tracker.ended()
        #expect(second.value == 1, "the later one fires on its own terms")
    }

    @Test("the bound: a handler is never kept past it, even with an event never handled")
    func trackerBound() {
        let tracker = BackgroundEventsTracker()
        let fired = Counter()
        tracker.add { fired.bump() }
        tracker.began()
        tracker.eventsFinished()
        #expect(fired.value == 0)
        tracker.fireNow()
        #expect(fired.value == 1)
        tracker.ended()
        #expect(fired.value == 1)
    }
}

final class Counter: @unchecked Sendable {
    // @unchecked: `count` is touched only under `lock`.
    private let lock = NSLock()
    private var count = 0

    func bump() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

/// A wall clock the test moves.
final class MovableClock: @unchecked Sendable {
    // @unchecked: `current` is touched only under `lock`.
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_800_000_000)

    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds } }
}
