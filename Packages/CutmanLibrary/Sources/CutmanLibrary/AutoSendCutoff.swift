import Foundation

/// The rule of automatic sending (ARCHITETTURA § 5.3): only videos recorded
/// after the switch was turned on leave the phone by themselves. Personal
/// videos already in the library never do.
///
/// `NewVideoWatcher` applies it to the library; `AutoSendFilter` is the pure
/// part (tested without PhotoKit).
public struct AutoSendCutoff: Sendable, Hashable {
    /// When the operator turned automatic sending on.
    public let enabledAt: Date

    public init(enabledAt: Date) {
        self.enabledAt = enabledAt
    }

    /// Whether a video created at `creationDate` may be sent automatically.
    /// A video without a creation date is never sent automatically.
    public func allowsAutomaticSend(creationDate: Date?) -> Bool {
        guard let creationDate else { return false }
        return creationDate >= enabledAt
    }
}
