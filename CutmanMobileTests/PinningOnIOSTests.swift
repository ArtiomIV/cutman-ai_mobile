import CutmanProtocol
import Foundation
import Security
import Testing

/// The SPKI pin computed by iOS's Security framework (the package tests run
/// it on macOS only). Same certificates and openssl pins as the package's
/// Resources/Pinning, inlined.
@Suite("SPKI pinning on iOS")
struct PinningOnIOSTests {
    static let p256A =
        "MIIBIDCByAIJAKOj6QswFu3HMAoGCCqGSM49BAMCMBgxFjAUBgNVBAMMDWN1dG1hbi10ZXN0LWEwIBcNMjYxMjE4MDEyMTQzWhgPMjEyNjExMjQwMTIxNDNaMBgxFjAUBgNVBAMMDWN1dG1hbi10ZXN0LWEwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAATzScibhKw+yR6qA4yvo7f69b7LTsnCRtZP6+8DOopBkNpPouXfiFhLxbX9HmdPrZMu4G6ydLwBiwF7zWIMWac/MAoGCCqGSM49BAMCA0cAMEQCIHDba5EH54KLcTE82VWkLZavp7JX/UdDg6p6xTWEoFTaAiBQNDzMxdQzDDryD4xeugTElDPdJuoMPnJrgLS1hJiVgA=="
    static let p256APin = "B9XlUiDXj-yn2GsyIgPaf3Acqd8gpTNeEE2mBhDSg8A"
    static let p256B =
        "MIIBITCByAIJAIiK8/srE08QMAoGCCqGSM49BAMCMBgxFjAUBgNVBAMMDWN1dG1hbi10ZXN0LWIwIBcNMjYxMjE4MDEyMTQzWhgPMjEyNjExMjQwMTIxNDNaMBgxFjAUBgNVBAMMDWN1dG1hbi10ZXN0LWIwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAATBcf2YMQw/EN2AZu8mI54lelH2Z3o3eolx1ReNC4tPGxJLh5ZeAHEWQprEzJFCmCy/ydgByHUpLW8ebpvmztP6MAoGCCqGSM49BAMCA0gAMEUCIQCBu5qUSaYt265gRlrMYPnKxyNbxARUsyQj24svcP3e4wIgHE3wYZIgWGpTXu36ccTVXzuRD96OJ7ZG5vLcOJitCXs="
    static let p256BPin = "Xo_Y6mAp5Ariu-TLo_EuhuXU58zc5TX3yewPcoM-rnM"
    static let rsa =
        "MIICsjCCAZoCCQCRGC20VfoASTANBgkqhkiG9w0BAQsFADAaMRgwFgYDVQQDDA9jdXRtYW4tdGVzdC1yc2EwIBcNMjYxMjE4MDEyMTQzWhgPMjEyNjExMjQwMTIxNDNaMBoxGDAWBgNVBAMMD2N1dG1hbi10ZXN0LXJzYTCCASIwDQYJKoZIhvcNAQEBBQADggEPADCCAQoCggEBALFRsgloamcvQ9pyhJG1kiwJ9dJbYw4oFMehiUzuXFrqzZrvhTYJKYv4Gorlt+L6/HZoWyzi6j4dVHRJeI0hQ5Phd+uolaJohoYSYmumtMKpLFSuEacnMXY3C48Y7n4djGApBzijizDCHmN61gE8Bx0vbHxcEgGxJGXLytJY1p8akt3QPWpAPeP9yfBFTz8S6gSSrlJf8CgDsS3YN2Glxn+gEHATKy1i0jIk4cAhyO++67brGgFWHy9Y7z8HZTKilP6Tfmh9dWHU7MV4ea4/bBIUswGptv1zCubyifeSbaZiynKZ5ZuZV/iwTRcfk/sxqDaQQWi3NO+Xzu3H6k18Yy8CAwEAATANBgkqhkiG9w0BAQsFAAOCAQEARZJ+/J68Kne3D1UpLOTpSX8VrruqfMDJsvdGngavAr5saDrBCOk07Resnc9EZ3iVrggXoaG/TCFS+nVrPxTXKhFkS5dkLC4g2n9/dinIZq9ItMwvbGwiwtC17NntRdtvzAoZ+0eBzRssiMrELb54JQ76i78iDp/wB4cNLjK6LOUr+j0nWVspiEaBEXJRh6jQxaOvQJLZdLAFXSk9AiSmLbtcRqqhcXtDghGoKxrG2/wHj7aE93jBH6DyVJ89lRLwnCJznNFwsMTTBm2lEVZlqxJrN0RLRQLydv5+6hoJabyq95xPwR/qDV6T0NhbvG6ka7R/0fK/SGfxtpxuM/yarA=="
    static let rsaPin = "9dBBcvtKxFOf-iCpCGNarEMfShN72FdF2qi4qJmZNRk"

    private func trust(_ base64: String) throws -> SecTrust {
        let der = try #require(Data(base64Encoded: base64))
        let certificate = try #require(SecCertificateCreateWithData(nil, der as CFData))
        var trust: SecTrust?
        #expect(SecTrustCreateWithCertificates(certificate, SecPolicyCreateBasicX509(), &trust) == errSecSuccess)
        return try #require(trust)
    }

    @Test("iOS computes openssl's pin for a P-256 certificate")
    func pins() throws {
        #expect(SPKIPin.pin(ofLeafOf: try trust(Self.p256A)) == Self.p256APin)
        #expect(SPKIPin.pin(ofLeafOf: try trust(Self.p256B)) == Self.p256BPin)
        #expect(SPKIPin.pin(ofLeafOf: try trust(Self.rsa)) == nil)
    }

    @Test("the evaluator accepts only the pinned key")
    func evaluator() throws {
        let evaluator = PinnedTrustEvaluator(expectedPin: Self.p256APin)
        let method = NSURLAuthenticationMethodServerTrust
        #expect(evaluator.evaluate(authenticationMethod: method, serverTrust: try trust(Self.p256A)).disposition == .useCredential)
        #expect(
            evaluator.evaluate(authenticationMethod: method, serverTrust: try trust(Self.p256B)).disposition
                == .cancelAuthenticationChallenge)
        #expect(
            PinnedTrustEvaluator(expectedPin: Self.rsaPin).evaluate(
                authenticationMethod: method, serverTrust: try trust(Self.rsa)
            ).disposition == .cancelAuthenticationChallenge)
    }
}
