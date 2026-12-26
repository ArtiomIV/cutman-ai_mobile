import AVFoundation
import CutmanCamera
import Foundation
import Observation

/// One video of a drive, played from where it is: nothing is copied to the
/// phone. The file stays open until `close`.
@MainActor
@Observable
final class DriveWatch {
    enum State: Equatable {
        case opening, ready
        case stopped(DriveRefusal)
    }

    let video: DriveVideo
    let player = AVPlayer()
    private(set) var state = State.opening
    private(set) var isPlaying = false
    /// The drive is behind: the picture is still, and it goes on by itself.
    private(set) var isWaiting = false
    private(set) var position = 0.0
    private(set) var length: Double
    @ObservationIgnored private let whyStopped: @MainActor () async -> DriveRefusal
    @ObservationIgnored private var file: ScopedFile?
    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored private var seeking: Task<Void, Never>?
    /// Where the finger is: many come, the player gets the latest.
    @ObservationIgnored private var wanted: Double?
    @ObservationIgnored private var playedBefore = false

    /// - Parameter whyStopped: asked when the player cannot go on.
    init(_ video: DriveVideo, whyStopped: @escaping @MainActor () async -> DriveRefusal) {
        self.video = video
        length = video.seconds ?? 0
        self.whyStopped = whyStopped
    }

    func open(_ file: ScopedFile) async {
        self.file = file
        await Self.sound(isOn: true)
        // The drive went while the camera was closing.
        guard state == .opening else { return }
        player.replaceCurrentItem(with: AVPlayerItem(url: file.url))
        player.play()
        following = Task { [weak self] in
            while !Task.isCancelled, await self?.follow() == true { try? await Task.sleep(for: .milliseconds(100)) }
        }
    }

    /// - Returns: whether there is still something to follow.
    private func follow() async -> Bool {
        guard let item = player.currentItem else { return false }
        if item.status == .failed {
            let why = await whyStopped()
            if !Task.isCancelled { stop(why) }
            return false
        }
        if item.status == .readyToPlay {
            if state == .opening { state = .ready }
            let seconds = item.duration.seconds
            if seconds.isFinite, seconds != length { length = seconds }
        }
        let status = player.timeControlStatus
        if isPlaying != (status != .paused) { isPlaying = status != .paused }
        if isWaiting != (status == .waitingToPlayAtSpecifiedRate) { isWaiting = status == .waitingToPlayAtSpecifiedRate }
        let now = player.currentTime().seconds
        if wanted == nil, now.isFinite, now != position { position = now }
        return true
    }

    /// It does not go on, and says why.
    func stop(_ why: DriveRefusal) {
        if case .stopped = state { return }
        state = .stopped(why)
        following?.cancel()
        player.pause()
        (isPlaying, isWaiting) = (false, false)
    }

    // MARK: - What the operator does

    func toggle() {
        if isPlaying { return pause() }
        guard state == .ready else { return }
        // At the end: again from the start.
        if position >= length - 0.2 { seek(to: 0) }
        player.play()
        isPlaying = true
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    func touched() {
        playedBefore = isPlaying
        pause()
    }

    func left() {
        if playedBefore, position < length - 0.2 { toggle() }
    }

    func seek(to seconds: Double) {
        guard state == .ready else { return }
        position = seconds
        wanted = seconds
        guard seeking == nil else { return }
        seeking = Task {
            while let next = wanted {
                let near = CMTime(seconds: 0.1, preferredTimescale: 600)
                _ = await player.seek(
                    to: CMTime(seconds: next, preferredTimescale: 600), toleranceBefore: near, toleranceAfter: near)
                if wanted == next { wanted = nil }
            }
            seeking = nil
        }
    }

    /// The file is let go before anybody else touches it.
    func close() async {
        following?.cancel()
        player.pause()
        player.replaceCurrentItem(with: nil)
        guard let file else { return }
        self.file = nil
        await Task.detached { file.close() }.value
        await Self.sound(isOn: false)
    }

    /// Heard also with the phone on silent, as in Photos. The camera takes the
    /// sound back by itself when it opens.
    private static func sound(isOn: Bool) async {
        await Task.detached {
            let session = AVAudioSession.sharedInstance()
            if isOn { try? session.setCategory(.playback, mode: .moviePlayback) }
            try? session.setActive(isOn, options: isOn ? [] : .notifyOthersOnDeactivation)
        }.value
    }
}
