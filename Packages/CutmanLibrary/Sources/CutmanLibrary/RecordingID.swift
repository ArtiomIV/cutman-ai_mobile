import CryptoKit
import Foundation

/// The `recording_id` the phone sends to the regia (PROTOCOL.md § 8): stable
/// for a recording, so a re-send resumes instead of copying, but without the
/// PhotoKit identifier itself (it never leaves the phone).
///
/// Format: `pk1-` + base64url, no padding, of SHA-256 over the UTF-8 bytes of
/// the asset's `localIdentifier`: 4 + 43 = **47 characters**, well inside the
/// contract's 128 (`UploadCreate.recording_id`), so nothing is truncated.
/// `pk1` = "PhotoKit, version 1": the camera (M5) will use its own prefix, so
/// the two can never collide.
///
/// The `localIdentifier` is stable for the life of the asset in this phone's
/// library; the same video on another iPhone (iCloud Photos) has another one,
/// which is what the regia wants (the pair is phone + recording).
public enum RecordingID {
    public static let prefix = "pk1-"
    /// `prefix` + 43 characters of base64url.
    public static let length = 47

    public static func make(localIdentifier: String) -> String {
        let digest = SHA256.hash(data: Data(localIdentifier.utf8))
        let base64url = Data(digest).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return prefix + base64url
    }
}
