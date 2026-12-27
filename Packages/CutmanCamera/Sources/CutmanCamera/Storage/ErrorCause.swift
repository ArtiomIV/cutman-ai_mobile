import Foundation

/// An error of iOS as it can be written down and compared.
public struct ErrorCause: Codable, Sendable, Equatable {
    public var domain: String
    public var code: Int
    public var text: String

    public init(domain: String, code: Int, text: String) {
        self.domain = domain
        self.code = code
        self.text = text
    }

    /// An error of this app: `text` is its case.
    var isOurs: Bool { domain.hasPrefix("Cutman") }

    /// `AVAudioSession.ErrorCode.insufficientPriority`, «!pri»: a phone call has
    /// the sound. iOS puts it under a general error that names no microphone.
    var isSoundTaken: Bool { domain == NSOSStatusErrorDomain && code == 0x2170_7269 }

    /// The words of iOS may have a name in them.
    var withoutNames: ErrorCause { isOurs ? self : ErrorCause(domain: domain, code: code, text: "") }

    /// «AVFoundation -11819».
    // not translated: a code, as iOS writes it
    var short: String { isOurs ? text : "\(domain.replacing("ErrorDomain", with: "")) \(code)" }

    /// The error, then those under it.
    public static func chain(_ error: any Error) -> [ErrorCause] { chain(error, depth: 0) }

    private static func chain(_ error: any Error, depth: Int) -> [ErrorCause] {
        // Nothing keeps an error from being under itself.
        guard depth < 5 else { return [] }
        if let causes = (error as? MovieWriterError)?.causes, !causes.isEmpty { return causes }
        let system = error as NSError
        // An error of ours has no words of its own, only its case.
        let isOurs = error is DriveError || error is MovieWriterError || error is CaptureError
        let words = [system.localizedDescription, system.localizedFailureReason].compactMap { $0 }
        let first = ErrorCause(
            domain: system.domain, code: system.code, text: isOurs ? "\(error)" : words.joined(separator: " "))
        return [first] + system.underlyingErrors.flatMap { chain($0, depth: depth + 1) }
    }
}

extension [ErrorCause] {
    /// The drive refuses every file. Only what can mean nothing else: a missing
    /// permission, or a drive just pulled out, must not be told as this.
    var isReadOnlyDrive: Bool {
        contains {
            $0.domain == NSPOSIXErrorDomain && $0.code == Int(EROFS)
                || $0.domain == NSCocoaErrorDomain && $0.code == CocoaError.fileWriteVolumeReadOnly.rawValue
        }
    }
}
