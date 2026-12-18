import Photos

/// Access to the photo library, as the app needs to know it.
///
/// The app only READS the library (CLAUDE.md rule 7: it never deletes nor
/// writes). Reading needs PhotoKit's `.readWrite` access level: `.addOnly`
/// allows only adding, not reading.
public enum LibraryAuthorization: String, Sendable, CaseIterable {
    /// Never asked yet.
    case notDetermined
    /// Parental controls or a profile forbid it; the user cannot change it.
    case restricted
    /// The user said no (they can change it in Settings).
    case denied
    /// Only the videos the user picked are visible. Videos recorded later
    /// with the Camera app are NOT added to the selection by iOS, so the
    /// automatic sending sees nothing new: it needs full access.
    case limited
    /// Every video is visible.
    case full

    public init(_ status: PHAuthorizationStatus) {
        switch status {
        case .notDetermined: self = .notDetermined
        case .restricted: self = .restricted
        case .denied: self = .denied
        case .limited: self = .limited
        case .authorized: self = .full
        @unknown default: self = .denied
        }
    }

    /// Some videos can be listed.
    public var canRead: Bool {
        self == .full || self == .limited
    }

    /// New recordings can be discovered (automatic sending).
    public var canSeeNewRecordings: Bool {
        self == .full
    }
}

/// The library's authorization, with an async request.
public enum PhotoLibraryAccess {
    public static func current() -> LibraryAuthorization {
        LibraryAuthorization(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    /// Shows the system prompt when not determined yet; otherwise returns the
    /// current state at once.
    public static func request() async -> LibraryAuthorization {
        LibraryAuthorization(await PHPhotoLibrary.requestAuthorization(for: .readWrite))
    }
}
