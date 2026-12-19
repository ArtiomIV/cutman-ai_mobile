import CutmanProtocol
import Foundation

@testable import CutmanTransfer

/// A `PartTransport` the test drives by hand: `start` only records the parts
/// (as the background session would queue them); the test then delivers or
/// fails each one, and the event reaches the queue before the call returns.
actor FakePartTransport: PartTransport {
    struct Queued: Hashable {
        let part: PartUpload
        let token: String
    }

    private let regia: FakeRegia
    private weak var sink: (any PartEventSink)?
    /// Parts queued and not finished yet, keyed by (upload, index).
    private var queued: [String: [Int: Queued]] = [:]
    /// Every `start` call, in order: the indexes it carried.
    private(set) var startCalls: [[Int]] = []
    private(set) var cancelCalls: [String] = []
    /// `invalidate()` was called (the runtime was shut down).
    private(set) var invalidated = false
    /// The next `inFlight` opens `reached`, then waits for `release`.
    private var inFlightHold: (reached: Gate, release: Gate)?

    func set(inFlightHold: (reached: Gate, release: Gate)?) { self.inFlightHold = inFlightHold }

    init(regia: FakeRegia) {
        self.regia = regia
    }

    func attach(_ sink: any PartEventSink) {
        self.sink = sink
    }

    func start(_ parts: [PartUpload], token: Secret) {
        startCalls.append(parts.map(\.index))
        for part in parts {
            queued[part.uploadID, default: [:]][part.index] = Queued(part: part, token: token.revealed)
        }
    }

    func inFlight(uploadID: String) async -> Set<Int> {
        if let hold = inFlightHold {
            inFlightHold = nil
            hold.reached.open()
            await hold.release.wait()
        }
        return Set(queued[uploadID]?.keys.map { $0 } ?? [])
    }

    func cancel(uploadID: String) {
        cancelCalls.append(uploadID)
        queued[uploadID] = nil
    }

    func invalidate() {
        invalidated = true
        queued = [:]
        sink = nil
    }

    /// Every part queued now, sorted.
    func pending() -> [PartUpload] {
        queued.values.flatMap { $0.values.map(\.part) }.sorted { ($0.uploadID, $0.index) < ($1.uploadID, $1.index) }
    }

    /// Sends one queued part to the regia (reading its file as iOS would)
    /// and hands the outcome to the queue.
    func deliver(_ uploadID: String, _ index: Int) async {
        guard let entry = queued[uploadID]?.removeValue(forKey: index) else { return }
        let result: Result<PartReceived, PartFailure>
        if let body = try? Data(contentsOf: entry.part.fileURL) {
            result = await regia.receivePart(
                uploadID: uploadID, index: index, token: entry.token, body: body, sha256: entry.part.sha256)
        } else {
            result = .failure(.fileUnreadable)
        }
        await sink?.handle(partEvent(entry.part, result))
    }

    /// Delivers every queued part, including those queued while delivering
    /// (retries), until nothing is left (bounded, so a bug cannot loop).
    func deliverAll() async {
        for _ in 0..<100 {
            guard let next = pending().first else { return }
            await deliver(next.uploadID, next.index)
        }
    }

    /// Ends one queued part with `failure` instead of sending it.
    func fail(_ uploadID: String, _ index: Int, with failure: PartFailure) async {
        guard let entry = queued[uploadID]?.removeValue(forKey: index) else { return }
        await sink?.handle(partEvent(entry.part, .failure(failure)))
    }

    /// Sends one queued part to the regia, but the answer is lost on the way
    /// (PROTOCOL.md § 1): the queue sees `failure` though the part is in.
    func deliverLosingAnswer(_ uploadID: String, _ index: Int, with failure: PartFailure) async {
        guard let entry = queued[uploadID]?.removeValue(forKey: index),
            let body = try? Data(contentsOf: entry.part.fileURL)
        else { return }
        _ = await regia.receivePart(
            uploadID: uploadID, index: index, token: entry.token, body: body, sha256: entry.part.sha256)
        await sink?.handle(partEvent(entry.part, .failure(failure)))
    }

    /// Hands the queue an event of the transport's past (a late completion).
    func inject(_ event: PartEvent) async {
        await sink?.handle(event)
    }

    /// What iOS does on a forced quit: every queued task disappears.
    func dropEverything() {
        queued = [:]
    }
}
