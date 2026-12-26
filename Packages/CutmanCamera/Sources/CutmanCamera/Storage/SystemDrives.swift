import AVFoundation
import Foundation

/// The drives iOS sees. On an iPhone without support the list stays empty.
/// iOS keeps the list up to date by itself; the free space is read at every
/// question.
public struct SystemDrives: DriveProviding {
    public init() {}

    private var devices: [AVExternalStorageDevice] {
        AVExternalStorageDeviceDiscoverySession.shared?.externalStorageDevices.filter(\.isConnected) ?? []
    }

    public var isSupported: Bool { AVExternalStorageDeviceDiscoverySession.isSupported }

    public var access: DriveAccess {
        switch AVExternalStorageDevice.authorizationStatus {
        case .authorized: .granted
        case .notDetermined: .notAsked
        default: .denied
        }
    }

    public func requestAccess() async -> Bool { await AVExternalStorageDevice.requestAccess() }

    public var drives: [ExternalDrive] { devices.map(Self.describe) }

    private static func describe(_ device: AVExternalStorageDevice) -> ExternalDrive {
        ExternalDrive(
            id: id(device), name: device.displayName ?? String(localized: "Supporto esterno"),
            // -1 = iOS could not read it.
            freeBytes: device.freeSize < 0 ? nil : Int64(device.freeSize),
            isRecommended: !device.isNotRecommendedForCaptureUse)
    }

    private static func id(_ device: AVExternalStorageDevice) -> String {
        device.uuid?.uuidString ?? device.displayName ?? "drive"  // not translated: an id
    }

    public func changes() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let watch = AVExternalStorageDeviceDiscoverySession.shared?
                .observe(\.externalStorageDevices) { _, _ in continuation.yield() }
            // Held until nobody listens any more.
            let box = Unchecked(watch)
            continuation.onTermination = { _ in box.value?.invalidate() }
        }
    }

    public func newFile(on id: String, extension: String) throws -> ScopedFile {
        guard access == .granted else { throw DriveError.noPermission }
        guard let device = devices.first(where: { Self.id($0) == id }) else { throw DriveError.missing }
        guard let url = try device.nextAvailableURLs(withPathExtensions: [`extension`]).first else {
            throw DriveError.noFile
        }
        return ScopedFile(url)
    }
}
