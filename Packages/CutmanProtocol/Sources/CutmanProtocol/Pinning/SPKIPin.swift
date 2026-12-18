import CryptoKit
import Foundation
import Security

/// The server key pin (PROTOCOL.md § 1):
/// `base64url(sha256(SubjectPublicKeyInfo DER of the leaf certificate))`,
/// without padding: the server's `spki_sha256`, the QR's `spki=`.
///
/// Only P-256 keys can match: the regia's identity is always P-256, so any
/// other key type is refused without hashing.
public enum SPKIPin {
    /// DER header of a P-256 SubjectPublicKeyInfo: SEQUENCE { SEQUENCE {
    /// id-ecPublicKey, prime256v1 }, BIT STRING (0 unused bits) }; the 65-byte
    /// uncompressed point (X9.63) follows.
    public static let p256SPKIPrefix = Data([
        0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01, 0x06, 0x08, 0x2A,
        0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00,
    ])

    /// The pin of a DER SubjectPublicKeyInfo.
    public static func pin(ofSPKI der: Data) -> String {
        Base64URL.encode(Data(SHA256.hash(data: der)))
    }

    /// The SPKI DER of a P-256 public key; `nil` for any other key.
    public static func p256SPKI(of key: SecKey) -> Data? {
        guard let attributes = SecKeyCopyAttributes(key) as? [CFString: Any],
            let type = attributes[kSecAttrKeyType] as? String,
            type == (kSecAttrKeyTypeECSECPrimeRandom as String),
            let bits = (attributes[kSecAttrKeySizeInBits] as? NSNumber)?.intValue, bits == 256
        else { return nil }
        guard let point = SecKeyCopyExternalRepresentation(key, nil) as Data?, point.count == 65,
            point.first == 0x04,
            // CryptoKit checks that the point is on the curve.
            (try? P256.Signing.PublicKey(x963Representation: point)) != nil
        else { return nil }
        return p256SPKIPrefix + point
    }

    /// The pin of the leaf certificate of `trust`, or `nil` if the leaf's key
    /// is not P-256. Does not evaluate the trust: the certificate is
    /// self-signed and only its key matters.
    public static func pin(ofLeafOf trust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else {
            return nil
        }
        return pin(of: leaf)
    }

    /// The pin of a certificate, or `nil` if its key is not P-256.
    public static func pin(of certificate: SecCertificate) -> String? {
        guard let key = SecCertificateCopyKey(certificate), let spki = p256SPKI(of: key) else { return nil }
        return pin(ofSPKI: spki)
    }
}

/// Decides a TLS challenge for a pinned regia: the server's leaf key must
/// have exactly the pin from the QR. There is no fallback to the system's
/// trust evaluation and no "accept all", not even in DEBUG builds.
public struct PinnedTrustEvaluator: Sendable, Equatable {
    public let expectedPin: String

    public init(expectedPin: String) {
        self.expectedPin = expectedPin
    }

    /// The decision for one authentication challenge, as a pure function.
    ///
    /// - server trust whose leaf key matches the pin: `.useCredential` with
    ///   that trust;
    /// - server trust that does not match, no trust at all, or any other
    ///   authentication method (client certificate, HTTP auth...):
    ///   `.cancelAuthenticationChallenge`.
    public func evaluate(
        authenticationMethod: String,
        serverTrust: SecTrust?
    ) -> (disposition: URLSession.AuthChallengeDisposition, credential: URLCredential?) {
        guard authenticationMethod == NSURLAuthenticationMethodServerTrust, let serverTrust,
            matches(serverTrust)
        else { return (.cancelAuthenticationChallenge, nil) }
        return (.useCredential, URLCredential(trust: serverTrust))
    }

    public func matches(_ trust: SecTrust) -> Bool {
        guard let pin = SPKIPin.pin(ofLeafOf: trust) else { return false }
        return constantTimeEquals(pin, expectedPin)
    }

    private func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8)
        let y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var difference: UInt8 = 0
        for index in x.indices {
            difference |= x[index] ^ y[index]
        }
        return difference == 0
    }
}

/// `URLSession` delegate that applies a `PinnedTrustEvaluator` to every
/// authentication challenge of its session.
public final class PinnedSessionDelegate: NSObject, URLSessionDelegate, Sendable {
    public let evaluator: PinnedTrustEvaluator
    private let rejections = LockedCounter()

    public init(evaluator: PinnedTrustEvaluator) {
        self.evaluator = evaluator
    }

    /// How many challenges this delegate refused. A refused server trust
    /// surfaces in URLSession as `URLError.cancelled`, which the client turns
    /// into `MobileAPIError.serverIdentityMismatch` when this count grew.
    public var rejectionCount: Int { rejections.value }

    public func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let decision = evaluator.evaluate(
            authenticationMethod: challenge.protectionSpace.authenticationMethod,
            serverTrust: challenge.protectionSpace.serverTrust
        )
        if decision.disposition != .useCredential {
            rejections.increment()
        }
        completionHandler(decision.disposition, decision.credential)
    }
}

/// A counter shared between URLSession's delegate queue and the callers.
final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.withLock { count }
    }

    func increment() {
        lock.withLock { count += 1 }
    }
}
