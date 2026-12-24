import CutmanProtocol
import Foundation

/// Stops and restarts the parts on their way (the phone is hot while the
/// camera works). One per app: every transport goes through `wrap`.
///
/// The queue hands all the parts of a video over at once, so not starting new
/// passes would not stop the video already open.
public final class SendingPause: @unchecked Sendable {
    // @unchecked: every mutable field is touched only under `lock`.
    private let lock = NSLock()
    private var isPaused = false
    /// Grows with every `set`: a slow earlier call never undoes a later one.
    private var turn = 0
    private var transports: [Weak] = []

    private struct Weak {
        weak var value: PausablePartTransport?
    }

    public init() {}

    /// `inner`, stopped and restarted by `set`. A new one starts in the
    /// current state. The result keeps `inner` alive (`LiveBackgroundSession`
    /// holds its transports weakly); nothing here keeps the result alive.
    public func wrap(_ inner: any PartTransport) -> any PartTransport {
        lock.withLock {
            let made = PausablePartTransport(inner, isPaused: isPaused, turn: turn)
            transports.removeAll { $0.value == nil }
            transports.append(Weak(value: made))
            return made
        }
    }

    /// Reaches every live wrapped transport and returns when they have
    /// stopped or restarted; the last call wins.
    public func set(_ paused: Bool) async {
        let (mine, live) = lock.withLock {
            isPaused = paused
            turn += 1
            return (turn, transports.compactMap(\.value))
        }
        for transport in live { await transport.set(paused, turn: mine) }
    }

    /// Transports still alive (tests).
    var liveCount: Int { lock.withLock { transports.filter { $0.value != nil }.count } }
}

/// A transport that can be stopped. While paused its parts are held here and
/// still count as in flight, so the queue waits for them as for parts iOS is
/// sitting on.
///
/// Parts that iOS kept from an EARLIER process cannot be held: their token and
/// file are not known here. An upload with only such parts goes on. One that
/// also has parts of ours is stopped whole (iOS's tasks are cancelled by
/// upload), and the queue's own check sends the earlier ones again after ours.
actor PausablePartTransport: PartTransport {
    private struct Key: Hashable {
        let uploadID: String
        let index: Int
    }

    private struct Entry {
        let part: PartUpload
        let token: Secret
    }

    private let inner: any PartTransport
    private var isPaused: Bool
    private var turn: Int
    /// Given to `inner`; those that ended are dropped at the next `start`.
    private var forwarded: [Key: Entry] = [:]
    /// Waiting for the end of the pause.
    private var held: [Key: Entry] = [:]
    private var invalidated = false
    /// One change at a time, in the order they came: none ever sees the half
    /// of another. No event is awaited in here, so the queue cannot deadlock.
    private var isBusy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(_ inner: any PartTransport, isPaused: Bool, turn: Int) {
        self.inner = inner
        self.isPaused = isPaused
        self.turn = turn
    }

    func set(_ paused: Bool, turn: Int) async {
        guard turn > self.turn else { return }
        self.turn = turn
        isPaused = paused
        await enter()
        defer { leave() }
        // The state NOW: a later call may have changed it while this waited.
        if isPaused { await takeBack() } else { await letGo() }
    }

    private func takeBack() async {
        for uploadID in Set(forwarded.keys.map(\.uploadID)) {
            let travelling = await inner.inFlight(uploadID: uploadID)
            // Resumed or ended meanwhile: the call that did it is next.
            guard isPaused, !invalidated else { return }
            let ours = forwarded.filter { $0.key.uploadID == uploadID }
            for key in ours.keys { forwarded[key] = nil }
            let back = ours.filter { travelling.contains($0.key.index) }
            guard !back.isEmpty else { continue }
            // Held first: they never look gone to the queue.
            held.merge(back) { _, new in new }
            await inner.cancel(uploadID: uploadID)
        }
    }

    private func letGo() async {
        let entries = held.values
        held = [:]
        // A part that ended in the very moment of the pause: its file went
        // with the regia's confirmation, there is nothing to send again.
        await forward(entries.filter { FileManager.default.fileExists(atPath: $0.part.fileURL.path) })
    }

    private func forward(_ entries: [Entry]) async {
        for entry in entries { forwarded[Self.key(entry.part)] = entry }
        // One call per opening of an upload (one token each), its parts in order.
        for group in Dictionary(grouping: entries, by: { "\($0.part.uploadID) \($0.part.epoch)" }).values {
            await inner.start(group.map(\.part).sorted { $0.index < $1.index }, token: group[0].token)
        }
    }

    // MARK: - PartTransport

    func attach(_ sink: any PartEventSink) async {
        await inner.attach(sink)
    }

    func start(_ parts: [PartUpload], token: Secret) async {
        await enter()
        defer { leave() }
        guard !invalidated else { return }
        guard isPaused else {
            // Resumed just now, its own turn still to come: older parts first.
            if !held.isEmpty { await letGo() }
            await forgetEnded()
            await forward(parts.map { Entry(part: $0, token: token) })
            return
        }
        for part in parts {
            let key = Self.key(part)
            if let current = held[key], current.part.epoch >= part.epoch { continue }
            held[key] = Entry(part: part, token: token)
        }
    }

    func inFlight(uploadID: String) async -> Set<Int> {
        await enter()
        defer { leave() }
        let travelling = await inner.inFlight(uploadID: uploadID)
        return travelling.union(held.keys.filter { $0.uploadID == uploadID }.map(\.index))
    }

    func cancel(uploadID: String) async {
        await enter()
        defer { leave() }
        held = held.filter { $0.key.uploadID != uploadID }
        forwarded = forwarded.filter { $0.key.uploadID != uploadID }
        await inner.cancel(uploadID: uploadID)
    }

    func invalidate() async {
        invalidated = true
        held = [:]
        forwarded = [:]
        await inner.invalidate()
    }

    /// Parts and tokens of what ended are not kept.
    private func forgetEnded() async {
        for uploadID in Set(forwarded.keys.map(\.uploadID)) {
            let travelling = await inner.inFlight(uploadID: uploadID)
            forwarded = forwarded.filter { $0.key.uploadID != uploadID || travelling.contains($0.key.index) }
        }
    }

    /// Parts held now, and parts remembered as given to `inner` (tests).
    var counts: (held: Int, forwarded: Int) { (held.count, forwarded.count) }
    var pausedNow: Bool { isPaused }

    // MARK: -

    private static func key(_ part: PartUpload) -> Key { Key(uploadID: part.uploadID, index: part.index) }

    private func enter() async {
        guard isBusy else {
            isBusy = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func leave() {
        if waiting.isEmpty { isBusy = false } else { waiting.removeFirst().resume() }
    }
}
