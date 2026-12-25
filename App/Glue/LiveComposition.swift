import CutmanAppModel
import CutmanProtocol
import CutmanTransfer
import Foundation
import SwiftData
import UIKit

/// The live app's pieces: Keychain, the queue on disk, PhotoKit, the pinned
/// regia. The only place that builds them.
@MainActor
enum LiveComposition {
    /// - Returns: the dependencies, and a sentence when the queue on disk
    ///   could not be opened (the app then works in memory and says so).
    static func dependencies() -> (AppDependencies, warning: String?) {
        let secrets = KeychainSecretStore()
        var warning: String?
        let container: ModelContainer
        do {
            container = try TransferStore.makeContainer(url: queueURL())
        } catch {
            warning = String(localized: "La lista dei video non si è potuta aprire: questa volta resta solo in memoria.")
            // In memory cannot fail but for a broken model: then nothing can work.
            container = try! TransferStore.makeContainer(url: nil)
        }
        let staging = (try? StagingArea.applicationDefault())
            ?? StagingArea(root: FileManager.default.temporaryDirectory.appendingPathComponent("staging"))
        try? staging.prepareRoot()
        let device = DeviceDescription(
            name: UIDevice.current.name, osVersion: UIDevice.current.systemVersion, appVersion: appVersion)
        var deps = AppDependencies.live(
            secrets: secrets, store: TransferStore(modelContainer: container), staging: staging,
            videos: PhotoVideoSource(camera: CameraArchive.live), preferences: AppPreferences(store: UserDefaultsStore()), device: device,
            sendingPause: SendingPause(),
            makeTransport: { endpoint, pin in
                // Parts go on while the app is suspended or killed (T16.13).
                LiveBackgroundSession.shared.transport(endpoint: endpoint, pin: pin)
            })
        deps.hotspot = LiveHotspotJoining()
        deps.pasteboard = LivePasswordPasteboard()
        if let camera = CameraArchive.live { deps.camera = camera }
        return (deps, warning)
    }

    /// `Application Support/CutmanTransfer/queue.store`.
    private static func queueURL() throws -> URL {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let folder = support.appendingPathComponent("CutmanTransfer", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("queue.store")
    }

    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}
