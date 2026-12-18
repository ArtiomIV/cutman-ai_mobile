import CryptoKit
import Foundation
import Security
import Testing

@testable import CutmanProtocol

@Suite("SPKI pinning")
struct PinningTests {
    /// Expected pins computed by openssl (see Resources/Pinning/pins.json).
    private func expectedPins() throws -> [String: String] {
        let object = try JSONSerialization.jsonObject(with: TestResources.pinning("pins.json"))
        return try #require(object as? [String: String])
    }

    private func certificate(_ name: String) throws -> SecCertificate {
        try #require(SecCertificateCreateWithData(nil, try TestResources.pinning(name) as CFData))
    }

    /// A trust object over one certificate, never evaluated.
    private func trust(_ name: String) throws -> SecTrust {
        var trust: SecTrust?
        let status = SecTrustCreateWithCertificates(try certificate(name), SecPolicyCreateBasicX509(), &trust)
        #expect(status == errSecSuccess)
        return try #require(trust)
    }

    @Test("the P-256 pin equals openssl's", arguments: ["p256_a.der", "p256_b.der"])
    func p256PinMatchesOpenSSL(name: String) throws {
        let expected = try #require(try expectedPins()[name])
        #expect(SPKIPin.pin(of: try certificate(name)) == expected)
        #expect(SPKIPin.pin(ofLeafOf: try trust(name)) == expected)
    }

    @Test("a non-P-256 key has no pin at all", arguments: ["rsa2048.der", "p384.der"])
    func otherKeysHaveNoPin(name: String) throws {
        #expect(SPKIPin.pin(of: try certificate(name)) == nil)
        #expect(SPKIPin.pin(ofLeafOf: try trust(name)) == nil)
    }

    @Test("the SPKI prefix is the real DER header of a P-256 key")
    func prefixMatchesTheServerVector() throws {
        let request = try TestResources.fixtureObject("request_pairing")
        let text = try #require(request["public_key"] as? String)
        let der = try #require(Data(base64Encoded: text))
        #expect(der.count == 91)
        #expect(der.prefix(SPKIPin.p256SPKIPrefix.count) == SPKIPin.p256SPKIPrefix)
        #expect(SPKIPin.p256SPKIPrefix.count == 26)
    }

    @Test("SPKI from a SecKey equals CryptoKit's derRepresentation")
    func spkiFromSecKey() throws {
        let key = P256.Signing.PrivateKey().publicKey
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass: kSecAttrKeyClassPublic,
            kSecAttrKeySizeInBits: 256,
        ]
        let secKey = try #require(SecKeyCreateWithData(key.x963Representation as CFData, attributes as CFDictionary, nil))
        #expect(SPKIPin.p256SPKI(of: secKey) == key.derRepresentation)
    }

    @Test("the evaluator accepts only the pinned key")
    func evaluatorMatch() throws {
        let pins = try expectedPins()
        let evaluator = PinnedTrustEvaluator(expectedPin: try #require(pins["p256_a.der"]))

        let accepted = evaluator.evaluate(
            authenticationMethod: NSURLAuthenticationMethodServerTrust, serverTrust: try trust("p256_a.der"))
        #expect(accepted.disposition == .useCredential)
        #expect(accepted.credential != nil)

        let otherP256 = evaluator.evaluate(
            authenticationMethod: NSURLAuthenticationMethodServerTrust, serverTrust: try trust("p256_b.der"))
        #expect(otherP256.disposition == .cancelAuthenticationChallenge)
        #expect(otherP256.credential == nil)
    }

    @Test("a non-P-256 certificate is refused even with its own openssl pin", arguments: ["rsa2048.der", "p384.der"])
    func evaluatorRefusesOtherKeyTypes(name: String) throws {
        let evaluator = PinnedTrustEvaluator(expectedPin: try #require(try expectedPins()[name]))
        let decision = evaluator.evaluate(
            authenticationMethod: NSURLAuthenticationMethodServerTrust, serverTrust: try trust(name))
        #expect(decision.disposition == .cancelAuthenticationChallenge)
    }

    @Test("no trust, or another authentication method, is refused")
    func evaluatorRefusesEverythingElse() throws {
        let evaluator = PinnedTrustEvaluator(expectedPin: try #require(try expectedPins()["p256_a.der"]))
        #expect(
            evaluator.evaluate(authenticationMethod: NSURLAuthenticationMethodServerTrust, serverTrust: nil).disposition
                == .cancelAuthenticationChallenge)
        for method in [
            NSURLAuthenticationMethodClientCertificate, NSURLAuthenticationMethodHTTPBasic,
            NSURLAuthenticationMethodDefault, NSURLAuthenticationMethodNTLM,
        ] {
            let decision = evaluator.evaluate(authenticationMethod: method, serverTrust: try trust("p256_a.der"))
            #expect(decision.disposition == .cancelAuthenticationChallenge, "\(method)")
        }
    }

    @Test("the pin comparison needs the exact text")
    func exactPin() throws {
        let pin = try #require(try expectedPins()["p256_a.der"])
        let trust = try trust("p256_a.der")
        #expect(PinnedTrustEvaluator(expectedPin: pin).matches(trust))
        #expect(!PinnedTrustEvaluator(expectedPin: pin + "=").matches(trust))
        #expect(!PinnedTrustEvaluator(expectedPin: String(pin.dropLast())).matches(trust))
        #expect(!PinnedTrustEvaluator(expectedPin: "").matches(trust))
        // The same digest in standard base64 is not the pin (this pin has a "-").
        let standardBase64 = pin.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        try #require(standardBase64 != pin)
        #expect(!PinnedTrustEvaluator(expectedPin: standardBase64).matches(trust))
        #expect(!PinnedTrustEvaluator(expectedPin: pin.lowercased()).matches(trust))
    }

    @Test("the session delegate cancels a challenge it cannot verify and counts it")
    func delegateCancels() async throws {
        let delegate = PinnedSessionDelegate(evaluator: PinnedTrustEvaluator(expectedPin: "x"))
        let space = URLProtectionSpace(
            host: "192.168.1.10", port: 8711, protocol: "https", realm: nil,
            authenticationMethod: NSURLAuthenticationMethodServerTrust)
        let challenge = URLAuthenticationChallenge(
            protectionSpace: space, proposedCredential: nil, previousFailureCount: 0, failureResponse: nil,
            error: nil, sender: DummySender())
        let disposition = await withCheckedContinuation { continuation in
            delegate.urlSession(URLSession.shared, didReceive: challenge) { disposition, _ in
                continuation.resume(returning: disposition)
            }
        }
        #expect(disposition == .cancelAuthenticationChallenge)
        #expect(delegate.rejectionCount == 1)
    }
}

private final class DummySender: NSObject, URLAuthenticationChallengeSender {
    func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
    func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
    func cancel(_ challenge: URLAuthenticationChallenge) {}
}
