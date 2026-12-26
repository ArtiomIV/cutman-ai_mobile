import CutmanCamera
import Foundation
import Observation
import UIKit

/// «Video sul supporto» (S15-S18): what the operator chose, is asked and is
/// watching. Which files, and how one is deleted, is in `DriveShelf`.
@MainActor
@Observable
final class DriveVideosDesk {
    enum Card: Equatable {
        case ask([DriveVideo])
        case working
        /// Not all of them went.
        case partial(DriveDeletion)
        /// Its file is not there, or is another: only the row can go.
        case forget(DriveVideo)
    }

    let shelf: DriveShelf
    let storage: TakeStorage
    private(set) var isSelecting = false
    private(set) var card: Card?
    /// Of the videos in the question: where else they are.
    private(set) var copies = DriveCopies()
    private(set) var watching: DriveWatch?
    /// What was deleted, for the seconds of a message.
    private(set) var said: CameraNotice?
    private var marked: Set<UUID> = []
    @ObservationIgnored private weak var host: CameraHost?
    /// Opening and closing a video, one at a time, in the order asked.
    @ObservationIgnored private var screening: Task<Void, Never>?
    @ObservationIgnored private var deleting: Task<Void, Never>?
    @ObservationIgnored private var hiding: Task<Void, Never>?

    init(host: CameraHost, store: RecordingStore, storage: TakeStorage) {
        self.host = host
        self.storage = storage
        shelf = DriveShelf(
            store: store, storage: storage, drives: host.parts.drives,
            pictures: URL.cachesDirectory.appendingPathComponent("DriveVideos", isDirectory: true)
        ) { [weak host] in host?.isRecording == true || host?.isStarting == true }
    }

    /// Something is in front of the whole camera.
    var isCovering: Bool { card != nil || watching != nil }
    var picked: [DriveVideo] { (shelf.videos ?? []).filter { marked.contains($0.id) && $0.isDeletable } }

    // MARK: - The page

    func opened() async { await shelf.open() }

    func closed() {
        shelf.close()
        isSelecting = false
        marked = []
        said = nil
        if card != .working { card = nil }
        closeVideo()
    }

    /// A drive came or went.
    func drivesChanged() async {
        if storage.drives.isEmpty {
            isSelecting = false
            marked = []
            // What it asked cannot be done any more.
            switch card {
            case .ask, .forget:
                card = nil
                if watching == nil { refuse(.disconnected) }
            default: break
            }
            watching?.stop(.disconnected)
        }
        await shelf.refresh()
    }

    // MARK: - The list

    func select(_ isOn: Bool) {
        isSelecting = isOn
        marked = []
        said = nil
    }

    func tap(_ video: DriveVideo) {
        if video.isOnlyNote {
            // Nothing to choose: there is no file to delete.
            if isSelecting { refuse(video.state == .gone ? .gone : .changed) } else { card = .forget(video) }
        } else if case .inUse(let use) = video.state {
            refuse(.inUse(use))
        } else if isSelecting {
            if marked.remove(video.id) == nil { marked.insert(video.id) }
        } else if video.state == .unplayable {
            host?.model.toast.show(DriveVideoWords.unplayable, .refused)
        } else {
            watch(video)
        }
    }

    func isPicked(_ video: DriveVideo) -> Bool { isSelecting && marked.contains(video.id) }

    private func refuse(_ why: DriveRefusal) { host?.model.toast.show(DriveVideoWords.why(why), .refused) }

    // MARK: - Watching

    private func watch(_ video: DriveVideo) {
        let watch = DriveWatch(video) { [weak self] in await self?.whyStopped(video.id) ?? .failed }
        watching = watch
        said = nil
        let before = screening
        screening = Task {
            await before?.value
            guard watching === watch else { return }
            await host?.movie(isShown: true)
            switch await shelf.file(of: video.id) {
            case .success(let file): await watch.open(file)
            case .failure(let why): watch.stop(why)
            }
        }
    }

    /// iOS only says that it cannot go on: the drive knows better.
    private func whyStopped(_ id: UUID) async -> DriveRefusal {
        storage.refresh()
        return await shelf.trouble(of: id) ?? .failed
    }

    func closeVideo() {
        guard let watch = watching else { return }
        watching = nil
        let before = screening
        screening = Task {
            await before?.value
            await watch.close()
            shelf.fileClosed()
            // Another one was opened meanwhile: the camera stays closed.
            if watching == nil { await host?.movie(isShown: false) }
        }
    }

    // MARK: - Deleting

    func askForPicked() {
        guard !picked.isEmpty else { return }
        ask(picked)
    }

    func askForWatched() {
        guard let watch = watching else { return }
        watch.pause()
        ask([watch.video])
    }

    private func ask(_ videos: [DriveVideo]) {
        copies = shelf.copies(of: videos, isInGallery: host?.parts.isInGallery ?? { _ in false })
        card = .ask(videos)
    }

    /// «Tieni», «Lascia», «Ho capito».
    func dismiss() {
        if card != .working { card = nil }
    }

    func confirm() {
        guard case .ask(let videos) = card else { return }
        card = .working
        closeVideo()
        deleting = Task {
            // A file that is open is not deleted.
            await screening?.value
            let result = await shelf.delete(videos.map(\.id))
            isSelecting = false
            marked = []
            if result.kept.isEmpty, result.deleted.isEmpty {
                // Pulled out before the first one: the list is empty.
                card = nil
                refuse(.disconnected)
            } else if result.kept.isEmpty {
                card = nil
                say(DriveVideoWords.deleted(result))
            } else {
                card = .partial(result)
                UIAccessibility.post(notification: .screenChanged, argument: nil)
            }
        }
    }

    func forget() {
        guard case .forget(let video) = card else { return }
        shelf.forget(video.id)
        card = nil
        say(DriveVideoWords.forgotten)
    }

    /// Everything asked so far is done (tests, fixtures).
    func settled() async {
        await screening?.value
        await deleting?.value
        await screening?.value
    }

    private func say(_ notice: CameraNotice) {
        said = notice
        UIAccessibility.post(notification: .announcement, argument: notice.spoken)
        hiding?.cancel()
        hiding = Task { [weak self, seconds = host?.parts.messageSeconds ?? 5] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.said = nil }
        }
    }
}
