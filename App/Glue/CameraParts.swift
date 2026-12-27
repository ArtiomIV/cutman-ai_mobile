import AVFoundation
import CutmanAppModel
import CutmanCamera
import CutmanLibrary
import Foundation
import UIKit

/// The three permissions of the camera (O14), asked one at a time.
struct CameraPermissions {
    enum Answer: Equatable, Sendable {
        case notAsked, granted, denied
    }

    enum Kind: CaseIterable, Sendable {
        case camera, microphone, photos
    }

    var answer: @MainActor (Kind) -> Answer
    var ask: @MainActor (Kind) async -> Void

    static let live = CameraPermissions(
        answer: { kind in
            switch kind {
            case .camera: answer(AVCaptureDevice.authorizationStatus(for: .video))
            case .microphone: answer(AVCaptureDevice.authorizationStatus(for: .audio))
            case .photos:
                switch PhotoLibraryAccess.current() {
                case .notDetermined: .notAsked
                // Limited is enough to add a video.
                case .limited, .full: .granted
                case .restricted, .denied: .denied
                }
            }
        },
        ask: { kind in
            switch kind {
            case .camera: _ = await AVCaptureDevice.requestAccess(for: .video)
            case .microphone: _ = await AVCaptureDevice.requestAccess(for: .audio)
            case .photos: _ = await PhotoLibraryAccess.request()
            }
        })

    private static func answer(_ status: AVAuthorizationStatus) -> Answer {
        switch status {
        case .authorized: .granted
        case .notDetermined: .notAsked
        default: .denied
        }
    }
}

struct BatteryReading: Equatable, Sendable {
    var percent: Int
    var isCharging: Bool

    @MainActor
    static func live() -> BatteryReading? {
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        guard device.batteryLevel >= 0 else { return nil }
        return BatteryReading(
            percent: Int((device.batteryLevel * 100).rounded()),
            isCharging: device.batteryState == .charging || device.batteryState == .full)
    }
}

/// The phone's free space. iOS answers slowly: it is read off the main
/// thread, and the camera uses the last answer.
final class FreeSpace: @unchecked Sendable {
    // @unchecked: `value` is touched only under `lock`.
    private let lock = NSLock()
    private var value: Int64?
    private let read: @Sendable () -> Int64?

    init(read: @escaping @Sendable () -> Int64?) {
        self.read = read
    }

    var bytes: Int64? { lock.withLock { value } }

    func refresh() async {
        await Task.detached { [self] in
            let now = read()
            lock.withLock { value = now }
        }.value
    }

    /// What iOS can give to something the user asked for: it empties its
    /// own caches if needed.
    static let live: @Sendable () -> Int64? = {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let values = try? home.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
        ])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }

    /// It never changes: read once.
    static let total: @Sendable () -> Int64? = {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let bytes = (try? home.resourceValues(forKeys: [.volumeTotalCapacityKey]))?.volumeTotalCapacity.map(Int64.init)
        return { bytes }
    }()
}

/// What `CameraHost` is made of: the phone's, or a fixture's.
struct CameraParts {
    /// Off the main thread: it reads every lens and compiles the shader.
    var makeDriver: @Sendable () async throws -> any CaptureDriving
    /// The imported and created LUTs; `nil` = only the app's own. Off the main
    /// thread: it reads the folder.
    var makeLibrary: @Sendable () -> LUTLibrary? = { nil }
    var store: RecordingStore?
    /// The life of the camera, in the folder of `store`.
    var journal: CameraJournal?
    var drives: any DriveProviding = SystemDrives()
    var saveCopy: @Sendable (UUID) async -> Bool
    /// Makes the copies still missing (`CameraArchive.finishCopies`).
    var finishCopies: @Sendable () async -> Void = {}
    /// Whether Photos has the copy of this identifier (`CameraArchive.isInGallery`).
    var isInGallery: @Sendable (String) -> Bool = { _ in false }
    var permissions: CameraPermissions
    var memory: any KeyValueStore
    var freeSpace: @Sendable () -> Int64?
    /// All of the phone's storage, for ProRes; `nil` = as for a small one.
    var totalSpace: @Sendable () -> Int64? = { nil }
    var battery: @MainActor () -> BatteryReading?
    var now: @Sendable () -> Date = { Date() }
    /// What iOS says, not the scene: also when the two do not agree.
    var isInFront: @MainActor @Sendable () -> Bool = { UIApplication.shared.applicationState == .active }
    /// Between two tries of a camera whose own part cannot be made.
    var engineSeconds = 5.0
    /// How long a passing message stays.
    var messageSeconds = 5.0
    /// How long «Annulla» is offered.
    var undoSeconds = 8.0
    /// How long the picture stays split after a value taken with one tap.
    var compareSeconds = 2.0
    var phoneButtons = PhoneButtons.live
    var calls = PhoneCalls()

    static func live() -> CameraParts {
        let archive = CameraArchive.live
        let journal = archive.map { CameraJournal(folder: $0.store.root) }
        return CameraParts(
            makeDriver: { try CaptureEngine.make(journal: journal) }, makeLibrary: { LUTLibrary.live() },
            store: archive?.store, journal: journal,
            saveCopy: { id in await archive?.saveCopy(id) ?? false }, finishCopies: { await archive?.finishCopies() },
            isInGallery: { archive?.isInGallery($0) ?? false },
            permissions: .live, memory: UserDefaultsStore(),
            freeSpace: FreeSpace.live, totalSpace: FreeSpace.total, battery: BatteryReading.live,
            calls: PhoneCalls(isLive: true))
    }
}

extension LUTLibrary {
    /// `Application Support/LUT`; `nil` when it cannot be made (disk full).
    static func live() -> LUTLibrary? {
        guard
            let support = try? FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        else { return nil }
        return try? LUTLibrary(root: support.appendingPathComponent("LUT", isDirectory: true))
    }
}
